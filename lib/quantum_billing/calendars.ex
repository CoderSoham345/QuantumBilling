defmodule QuantumBilling.Calendars do
  @moduledoc """
  Sends a business's compliance deadlines to its calendars, one way only, and
  reads connected Google Calendar / CalDAV reminders read-only for the filing
  calendar view.

  Google Calendar and CalDAV are pushed to by `CalendarSyncWorker`; the feed is
  a private URL built on request. A failed sync never blocks saving a task: it
  is recorded on the connection as a fixed sentence and retried.
  """

  import Ecto.Query, warn: false

  alias QuantumBilling.Accounts.{Scope, User}
  alias QuantumBilling.Audit
  alias QuantumBilling.Businesses
  alias QuantumBilling.Businesses.Membership
  alias QuantumBilling.Calendars.CaldavClient
  alias QuantumBilling.Calendars.Connection
  alias QuantumBilling.Calendars.EventLink
  alias QuantumBilling.Calendars.GoogleClient
  alias QuantumBilling.Calendars.ICS
  alias QuantumBilling.Compliance
  alias QuantumBilling.Compliance.Task
  alias QuantumBilling.Repo
  alias QuantumBilling.Settings
  alias QuantumBilling.Workers.CalendarSyncWorker

  @push_providers ~w(google caldav)
  @feed_token_bytes 32
  @feed_creator_left "The owner who created this link is no longer an owner of this business. " <>
                       "Create a new link so the current one stops working for them."
  @external_cache_ttl_seconds 60
  @external_rate_limit_window_seconds 10

  # Connections

  @doc "This business's connections, by provider."
  def connections(%Scope{} = scope) do
    in_business(scope, fn ->
      Connection
      |> Repo.all()
      |> Repo.preload(
        [connected_by: from(u in User, select: struct(u, [:id, :username, :email]))],
        prefix: "public"
      )
      |> Map.new(&{&1.provider, &1})
    end)
  end

  def change_caldav(attrs \\ %{}), do: Connection.caldav_changeset(%Connection{}, attrs)

  @doc """
  Saves a CalDAV connection once the server accepts the login; otherwise returns the reason.
  """
  def connect_caldav(%Scope{} = scope, attrs) do
    changeset = change_caldav(attrs)

    with {:ok, valid} <- Ecto.Changeset.apply_action(changeset, :insert),
         :ok <- verify_caldav(changeset, valid) do
      save_connection(scope, "caldav",
        secret: valid.password,
        url: valid.url,
        username: valid.username
      )
    end
  end

  defp verify_caldav(changeset, valid) do
    case CaldavClient.verify(valid.url, valid.username, valid.password) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error,
         changeset
         |> Ecto.Changeset.add_error(:url, caldav_problem(reason))
         |> Map.put(:action, :insert)}
    end
  end

  defp caldav_problem(:unauthorized), do: "the server refused this username or password"
  defp caldav_problem(:blocked), do: "cannot point inside the server's own network"
  defp caldav_problem(_reason), do: "this address did not answer as a CalDAV calendar"

  @doc "Saves a Google connection from the code in the OAuth callback."
  def connect_google(%Scope{} = scope, code, redirect_uri) do
    with {:ok, refresh_token} <- GoogleClient.exchange_code(code, redirect_uri) do
      save_connection(scope, "google", secret: refresh_token)
    end
  end

  @doc """
  Issues a new feed token and returns it once. Only its hash is kept; older URLs stop working.
  """
  def regenerate_feed(%Scope{} = scope) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(@feed_token_bytes), padding: false)

    with {:ok, _connection} <- save_connection(scope, "feed", feed_token_hash: hash(token)) do
      {:ok, token}
    end
  end

  defp save_connection(%Scope{} = scope, provider, changes) do
    in_business(scope, fn ->
      result =
        Repo.transact(fn ->
          with :ok <- lock_connecting_owner(provider, scope.user.id) do
            persist_connection(scope, provider, changes)
          end
        end)

      if match?({:ok, _}, result), do: enqueue_sync()
      result
    end)
  end

  defp lock_connecting_owner("feed", _user_id), do: :ok

  defp lock_connecting_owner(_provider, user_id) do
    case Repo.one(from m in owner_membership(user_id), select: m.id, lock: "FOR SHARE") do
      nil -> {:error, :not_owner}
      _id -> :ok
    end
  end

  defp persist_connection(scope, provider, changes) do
    connection = Repo.get_by(Connection, provider: provider) || %Connection{provider: provider}

    changeset =
      Ecto.Changeset.change(
        connection,
        Keyword.merge(changes, connected_by_id: scope.user.id, last_error: nil)
      )

    with {:ok, saved} <- Repo.insert_or_update(changeset) do
      Repo.delete_all(from l in EventLink, where: l.connection_id == ^saved.id)
      log(scope, "calendar_connected", saved)
      {:ok, saved}
    end
  end

  defp owner_membership(user_id) do
    business_id = Repo.business().id

    from m in Membership,
      where: m.user_id == ^user_id and m.business_id == ^business_id and m.role == "owner"
  end

  @doc """
  Drops a departing member's push connections and their cascading event links,
  and marks the feed for a new link if they created it.

  Runs inside the membership change. Returns the Google grants it removed, for
  `revoke_grants/1` once that change has committed: a request to Google must
  not hold the transaction open, nor be made for a change that rolls back.
  """
  def disconnect_member(business, user_id) do
    Repo.with_business(business, fn ->
      Repo.update_all(
        from(c in Connection, where: c.provider == "feed" and c.connected_by_id == ^user_id),
        set: [last_error: @feed_creator_left, updated_at: DateTime.utc_now(:second)]
      )

      {_count, removed} =
        Repo.delete_all(
          from c in Connection,
            where: c.connected_by_id == ^user_id and c.provider in @push_providers,
            select: c
        )

      for %Connection{provider: "google", secret: token} <- removed, is_binary(token), do: token
    end)
  end

  @doc "Asks Google to forget grants from `disconnect_member/2`. Best effort."
  def revoke_grants(tokens) when is_list(tokens), do: Enum.each(tokens, &GoogleClient.revoke/1)

  @doc """
  Removes a connection and revokes the Google grant. Events already sent stay in the calendar.
  """
  def disconnect(%Scope{} = scope, provider) when provider in ["google", "caldav", "feed"] do
    in_business(scope, fn ->
      case Repo.get_by(Connection, provider: provider) do
        nil ->
          {:error, :not_found}

        connection ->
          if provider == "google" and connection.secret,
            do: GoogleClient.revoke(connection.secret)

          with {:ok, deleted} <- Repo.delete(connection) do
            log(scope, "calendar_disconnected", deleted)
            {:ok, deleted}
          end
      end
    end)
  end

  def disconnect(%Scope{}, _provider), do: {:error, :not_found}

  defp log(scope, action, connection) do
    Audit.log_event(action, "CalendarConnection", connection.id,
      user_id: scope.user.id,
      details: %{provider: connection.provider}
    )
  end

  defp in_business(%Scope{business: business}, fun), do: Repo.with_business(business, fun)

  # Feed

  @doc "The feed for `slug` and `token`, or `:error`. Every failure looks the same."
  def feed(slug, token) when is_binary(slug) and is_binary(token) do
    with true <- Regex.match?(~r/\A[a-z0-9-]{1,100}\z/, slug),
         %{} = business <- Businesses.get_by_slug(slug) do
      Repo.with_business(business, fn ->
        with %Connection{feed_token_hash: stored} when is_binary(stored) <-
               Repo.get_by(Connection, provider: "feed"),
             true <- Plug.Crypto.secure_compare(stored, hash(token)) do
          {:ok, ICS.calendar(business.name, Enum.map(items(), &{uid(business, &1), &1}))}
        else
          _other -> :error
        end
      end)
    else
      _other -> :error
    end
  end

  defp hash(token), do: :crypto.hash(:sha256, token)

  # Read-only external events for the filing calendar

  @doc """
  Fetches read-only reminders from Google Calendar or CalDAV for `[start_date, end_date]`.

  Only the owner who connected the calendar sees external events by default.
  External events are never written to the database or to the audit log, and any
  event already recorded in `EventLink` is excluded so QuantumBilling deadlines
  do not appear twice. Returns `{:ok, events}` or `{:error, :external_unavailable}`.
  """
  def external_events(%Scope{} = scope, %Date{} = start_date, %Date{} = end_date, opts \\ []) do
    in_business(scope, fn ->
      timezone = Keyword.get(opts, :timezone) || business_timezone()

      owned_connections =
        Connection
        |> where([c], c.provider in @push_providers and c.connected_by_id == ^scope.user.id)
        |> Repo.all()

      if owned_connections == [] do
        {:ok, []}
      else
        case rate_limit_or_cached(scope.user.id, scope.business.id, start_date, end_date, fn ->
               fetch_all_external_events(owned_connections, start_date, end_date, timezone)
             end) do
          {:ok, raw_items} ->
            linked_ids = linked_external_ids(Enum.map(owned_connections, & &1.id))

            events =
              raw_items
              |> Enum.reject(&MapSet.member?(linked_ids, &1.external_id))
              |> Enum.sort_by(&{&1.date, &1.title})

            {:ok, events}

          {:error, _reason} ->
            {:error, :external_unavailable}
        end
      end
    end)
  end

  defp fetch_all_external_events(connections, start_date, end_date, timezone) do
    results =
      Enum.map(connections, fn conn ->
        fetch_single_connection_events(conn, start_date, end_date, timezone)
      end)

    errors = Enum.filter(results, &match?({:error, _}, &1))

    events =
      Enum.flat_map(results, fn
        {:ok, list} -> list
        {:error, _} -> []
      end)

    if errors != [] and events == [] do
      {:error, :external_unavailable}
    else
      {:ok, events}
    end
  end

  defp fetch_single_connection_events(
         %Connection{provider: "google"} = conn,
         start_date,
         end_date,
         timezone
       ) do
    with {:ok, token} <- GoogleClient.access_token(conn.secret),
         {:ok, raw_events} <- list_google_events(token, conn.calendar_id, start_date, end_date) do
      {:ok, normalize_external_events(raw_events, "google", timezone)}
    end
  end

  defp fetch_single_connection_events(
         %Connection{provider: "caldav"} = conn,
         start_date,
         end_date,
         timezone
       ) do
    case list_caldav_events(conn, start_date, end_date) do
      {:ok, raw_events} -> {:ok, normalize_external_events(raw_events, "caldav", timezone)}
      other -> other
    end
  end

  defp list_google_events(token, calendar_id, start_date, end_date) do
    if function_exported?(GoogleClient, :list_events, 4) do
      GoogleClient.list_events(token, calendar_id, start_date, end_date)
    else
      {:error, :not_implemented}
    end
  end

  defp list_caldav_events(conn, start_date, end_date) do
    if function_exported?(CaldavClient, :list_events, 5) do
      CaldavClient.list_events(conn.url, conn.username, conn.secret, start_date, end_date)
    else
      {:error, :not_implemented}
    end
  end

  defp normalize_external_events(raw_events, source, timezone) when is_list(raw_events) do
    Enum.flat_map(raw_events, fn ev ->
      case event_date_in_timezone(ev, timezone) do
        {:ok, date} ->
          title =
            ev[:title] || ev["title"] || ev[:summary] || ev["summary"] || "Calendar reminder"

          ext_id = to_string(ev[:external_id] || ev["external_id"] || ev[:id] || ev["id"] || "")

          if ext_id == "" do
            []
          else
            [
              %{
                key: "ext:#{source}:#{ext_id}",
                external_id: ext_id,
                title: to_string(title),
                date: date,
                category: :outside_calendar,
                source: source,
                read_only: true
              }
            ]
          end

        :error ->
          []
      end
    end)
  end

  defp normalize_external_events(_other, _source, _timezone), do: []

  defp event_date_in_timezone(ev, timezone) do
    cond do
      match?(%Date{}, ev[:date]) ->
        {:ok, ev[:date]}

      match?(%DateTime{}, ev[:starts_at]) ->
        {:ok, to_business_date(ev[:starts_at], timezone)}

      is_binary(ev[:starts_at]) ->
        case DateTime.from_iso8601(ev[:starts_at]) do
          {:ok, dt, _offset} -> {:ok, to_business_date(dt, timezone)}
          _ -> parse_date_string(ev[:starts_at])
        end

      is_binary(ev[:date]) ->
        parse_date_string(ev[:date])

      true ->
        :error
    end
  end

  defp parse_date_string(str) when is_binary(str) do
    case Date.from_iso8601(String.slice(str, 0, 10)) do
      {:ok, date} -> {:ok, date}
      _ -> :error
    end
  end

  defp to_business_date(%DateTime{} = dt, timezone) when is_binary(timezone) do
    case DateTime.shift_zone(dt, timezone) do
      {:ok, shifted} -> DateTime.to_date(shifted)
      _ -> DateTime.to_date(dt)
    end
  end

  defp to_business_date(%DateTime{} = dt, _timezone), do: DateTime.to_date(dt)

  defp business_timezone do
    org = Settings.get_organization()
    Map.get(org, :timezone) || "Asia/Kolkata"
  rescue
    _ -> "Asia/Kolkata"
  end

  defp linked_external_ids(connection_ids) do
    EventLink
    |> where([l], l.connection_id in ^connection_ids and not is_nil(l.external_id))
    |> select([l], l.external_id)
    |> Repo.all()
    |> MapSet.new(&to_string/1)
  end

  defp rate_limit_or_cached(user_id, business_id, start_date, end_date, fetcher) do
    table = ensure_external_cache_table()
    now = System.monotonic_time(:second)
    cache_key = {:ext_events, user_id, business_id, start_date, end_date}
    rate_key = {:ext_rate, user_id, business_id}

    case :ets.lookup(table, cache_key) do
      [{^cache_key, expires_at, cached_result}] when expires_at > now ->
        cached_result

      _ ->
        case :ets.lookup(table, rate_key) do
          [{^rate_key, last_at}] when now - last_at < @external_rate_limit_window_seconds ->
            case :ets.lookup(table, cache_key) do
              [{^cache_key, _exp, stale_result}] -> stale_result
              _ -> fetcher.()
            end

          _ ->
            :ets.insert(table, {rate_key, now})
            result = fetcher.()

            if match?({:ok, _}, result) do
              :ets.insert(table, {cache_key, now + @external_cache_ttl_seconds, result})
            end

            result
        end
    end
  rescue
    _ -> fetcher.()
  end

  defp ensure_external_cache_table do
    table = :quantum_billing_calendar_cache

    case :ets.whereis(table) do
      :undefined ->
        :ets.new(table, [:named_table, :public, :set, read_concurrency: true])

      _tid ->
        table
    end
  end

  # What goes on a calendar

  @doc """
  Open, non-private tasks plus GST returns due from today, including last year's March returns.
  """
  def items(%Date{} = today \\ Date.utc_today()) do
    task_items() ++ obligation_items(today)
  end

  defp task_items do
    # A private task stays off the business's shared calendar.
    Task
    |> where([t], t.status == "open" and not t.private)
    |> order_by([t], asc: t.due_date, asc: t.id)
    |> Repo.all()
    |> Enum.map(fn task ->
      %{
        key: "task:#{task.id}",
        title: task.title,
        description: task.notes,
        date: task.due_date,
        alarm_days: task.remind_days_before
      }
    end)
  end

  defp obligation_items(today) do
    organization = Settings.get_organization()
    lead = organization.reminder_lead_days || 7
    filings = Compliance.list_filings()

    # A filed return leaves the list, so remove_stale deletes its event.
    [today, Compliance.shift_months(today, -12)]
    |> Enum.flat_map(&Compliance.tracked_obligations(&1, organization, filings))
    |> Enum.reject(&(&1.status == "Filed"))
    |> Enum.filter(&(Date.compare(&1.due_date, today) != :lt))
    |> Enum.map(fn obligation ->
      %{
        key: "gst:#{obligation.type}:#{Date.to_iso8601(obligation.due_date)}",
        title: "#{obligation.type} due (#{obligation.period_label})",
        description: "GST return, tracked in QuantumBilling.",
        date: obligation.due_date,
        alarm_days: lead
      }
    end)
    |> Enum.uniq_by(& &1.key)
  end

  # The same event on every sync, so a retry never adds a second one.
  defp uid(business, item) do
    key = String.replace(item.key, ~r/[^A-Za-z0-9]+/, "-")
    "qb-#{business.id}-#{key}@quantumbilling"
  end

  # Sync

  @doc "Queues a sync if this business pushes to any calendar. Never raises."
  def enqueue_sync do
    if Repo.exists?(from c in Connection, where: c.provider in @push_providers) do
      %{} |> CalendarSyncWorker.new() |> Oban.insert()
    else
      :ok
    end
  rescue
    _error -> :error
  end

  @doc """
  Syncs every pushed calendar: `:ok` or `{:error, sentence}` for the first problem, after trying all.
  """
  def sync_all(%Date{} = today \\ Date.utc_today()) do
    from(c in Connection, where: c.provider in @push_providers)
    |> Repo.all()
    |> Enum.map(&sync(&1, today))
    |> Enum.find(:ok, &match?({:error, _message}, &1))
  end

  @doc """
  Syncs one connection and records how it went.

  No lock is held while a calendar is called, so removing or demoting an owner
  never waits for a sync. Instead the connection is checked again before each
  request, and each result is written under a short lock only while the
  connection is unchanged. A membership change therefore lets at most the
  request already in flight finish.
  """
  def sync(%Connection{} = connection, %Date{} = today \\ Date.utc_today()) do
    case Repo.get(Connection, connection.id) do
      nil -> :ok
      current -> record(current, sync_current(current, today))
    end
  end

  defp sync_current(connection, today) do
    with :ok <- check(connection),
         {:ok, client} <- open(connection) do
      items = items(today)
      links = links(connection)

      with :ok <- push(connection, client, items, links) do
        remove_stale(connection, client, items, links, today)
      end
    end
  end

  # `:ok` while `connection` may still send; `:gone` once it was removed or
  # connected again; `{:error, :former_owner}` if whoever connected it is no
  # longer an owner.
  defp check(connection, lock \\ :none) do
    current = fetch(connection.id, lock)

    cond do
      is_nil(current) or not same_target?(current, connection) -> :gone
      is_nil(current.connected_by_id) -> {:error, :former_owner}
      Repo.exists?(owner_membership(current.connected_by_id)) -> :ok
      true -> {:error, :former_owner}
    end
  end

  defp fetch(id, :none), do: Repo.get(Connection, id)

  defp fetch(id, :share),
    do: Repo.one(from c in Connection, where: c.id == ^id, lock: "FOR SHARE")

  defp same_target?(current, connection) do
    Map.take(current, [:provider, :connected_by_id, :secret, :url, :username, :calendar_id]) ==
      Map.take(connection, [:provider, :connected_by_id, :secret, :url, :username, :calendar_id])
  end

  # Writes the result of a request only while the connection is unchanged. The
  # lock lasts for these writes, never for a request.
  defp guarded(connection, write) do
    {:ok, result} =
      Repo.transaction(fn ->
        with :ok <- check(connection, :share) do
          write.()
          :ok
        end
      end)

    result
  end

  defp open(%Connection{provider: "google"} = connection) do
    with {:ok, token} <- GoogleClient.access_token(connection.secret) do
      {:ok, {:google, token, connection.calendar_id}}
    end
  end

  defp open(%Connection{provider: "caldav"} = connection) do
    {:ok, {:caldav, connection.url, connection.username, connection.secret}}
  end

  defp links(connection) do
    from(l in EventLink, where: l.connection_id == ^connection.id)
    |> Repo.all()
    |> Map.new(&{&1.item_key, &1})
  end

  # Stops at the first failure; what was sent stays recorded, so the retry resumes.
  defp push(connection, client, items, links) do
    business = Repo.business()

    Enum.reduce_while(items, :ok, fn item, :ok ->
      link = Map.get(links, item.key)
      print = fingerprint(item)

      if link && link.fingerprint == print do
        {:cont, :ok}
      else
        with :ok <- check(connection),
             {:ok, external_id, etag} <- send_event(client, uid(business, item), item, link),
             :ok <-
               guarded(connection, fn ->
                 save_link(connection, item, external_id, etag, print)
               end) do
          {:cont, :ok}
        else
          stop -> {:halt, stop}
        end
      end
    end)
  end

  defp send_event({:google, token, calendar_id}, uid, item, link) do
    event_id = Base.hex_encode32(uid, case: :lower, padding: false)
    GoogleClient.put_event(token, calendar_id, event_id, item, not is_nil(link))
  end

  defp send_event({:caldav, url, username, password}, uid, item, _link) do
    CaldavClient.put_event(url, username, password, uid, ICS.single_event(uid, item))
  end

  # An upsert, because connecting again clears the links while a sync may still
  # hold the ones it read.
  defp save_link(connection, item, external_id, etag, print) do
    changes = [external_id: external_id, etag: etag, fingerprint: print, due_date: item.date]

    Repo.insert!(
      struct!(EventLink, [connection_id: connection.id, item_key: item.key] ++ changes),
      on_conflict: [set: [updated_at: DateTime.utc_now(:second)] ++ changes],
      conflict_target: [:connection_id, :item_key]
    )
  end

  # Tasks leave once done or deleted; past GST deadlines stay as a record.
  defp remove_stale(connection, client, items, links, today) do
    current = MapSet.new(items, & &1.key)

    links
    |> Map.values()
    |> Enum.reject(&MapSet.member?(current, &1.item_key))
    |> Enum.filter(&removable?(&1, today))
    |> Enum.reduce_while(:ok, fn link, :ok ->
      with :ok <- check(connection),
           :ok <- delete_event(client, link),
           :ok <-
             guarded(connection, fn ->
               Repo.delete_all(from l in EventLink, where: l.id == ^link.id)
             end) do
        {:cont, :ok}
      else
        stop -> {:halt, stop}
      end
    end)
  end

  defp removable?(%EventLink{item_key: "task:" <> _id}, _today), do: true
  defp removable?(%EventLink{due_date: due_date}, today), do: Date.compare(due_date, today) != :lt

  defp delete_event({:google, token, calendar_id}, link) do
    GoogleClient.delete_event(token, calendar_id, link.external_id)
  end

  defp delete_event({:caldav, _url, username, password}, link) do
    CaldavClient.delete_event(link.external_id, username, password)
  end

  defp fingerprint(item) do
    {item.title, item.description, item.date, item.alarm_days}
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  # A connection removed or connected again during the sync is left alone.
  defp record(_connection, :gone), do: :ok

  defp record(connection, :ok) do
    write_status(connection, last_synced_at: DateTime.utc_now(:second), last_error: nil)
    :ok
  end

  defp record(connection, {:error, reason}) do
    message = problem(reason)
    write_status(connection, last_error: message)
    {:error, message}
  end

  # Matches on who connected it, so a sync never marks another owner's connection.
  defp write_status(connection, changes) do
    query =
      case connection.connected_by_id do
        nil -> from c in Connection, where: c.id == ^connection.id and is_nil(c.connected_by_id)
        id -> from c in Connection, where: c.id == ^connection.id and c.connected_by_id == ^id
      end

    Repo.update_all(query, set: [updated_at: DateTime.utc_now(:second)] ++ changes)
  end

  # Fixed sentences: a server's own error text might carry a credential.
  defp problem(:former_owner),
    do: "The owner who connected this calendar is no longer an owner of this business."

  defp problem(:reauthorize), do: "Google no longer accepts this connection. Connect it again."
  defp problem(:unauthorized), do: "The calendar refused the saved login. Connect it again."
  defp problem(:blocked), do: "The calendar address points inside the server's own network."
  defp problem(_reason), do: "The calendar did not respond as expected. It will be tried again."
end
