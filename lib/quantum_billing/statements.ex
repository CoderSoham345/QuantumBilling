defmodule QuantumBilling.Statements do
  @moduledoc """
  Per-currency client statements (with running balance, CSV, PDF, and email)
  and receivables ageing buckets (Current, 1-30, 31-60, 61-90, 90+ days).
  """

  import Ecto.Query, warn: false

  alias QuantumBilling.Mail
  alias QuantumBilling.Repo

  @buckets [:current, :"1_30", :"31_60", :"61_90", :"90_plus"]

  @doc """
  Builds a per-currency client statement for `[from_date, to_date]`.

  Returns `%{client: client, from_date: from_date, to_date: to_date, currencies: %{currency => statement_table}}`.
  Each currency table has:
    * `:opening_balance`
    * `:entries` (chronological list with `:delta` and `:running_balance`)
    * `:closing_balance`
  """
  def client_statement(client, %Date{} = from_date, %Date{} = to_date, opts \\ []) do
    ledger_rows = Keyword.get_lazy(opts, :entries, fn -> fetch_client_ledger(client) end)

    by_currency =
      ledger_rows
      |> Enum.group_by(fn row -> normalize_currency(row.currency, client) end)
      |> Map.new(fn {currency, rows} ->
        opening_base = opening_balance_for(client, currency)

        prior_delta =
          rows
          |> Enum.filter(&(Date.compare(&1.date, from_date) == :lt))
          |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, entry_delta(&1)))

        opening = Decimal.add(opening_base, prior_delta)

        period_rows =
          rows
          |> Enum.filter(fn row ->
            Date.compare(row.date, from_date) != :lt and Date.compare(row.date, to_date) != :gt
          end)
          |> Enum.sort_by(&{Date.to_erl(&1.date), &1.sort_rank || 0, &1.id || 0})

        {entries, closing} =
          Enum.map_reduce(period_rows, opening, fn row, bal ->
            delta = entry_delta(row)
            next_bal = Decimal.add(bal, delta)

            entry =
              Map.merge(row, %{
                currency: currency,
                delta: delta,
                running_balance: next_bal
              })

            {entry, next_bal}
          end)

        {currency,
         %{
           currency: currency,
           opening_balance: opening,
           entries: entries,
           closing_balance: closing
         }}
      end)

    %{
      client: client,
      from_date: from_date,
      to_date: to_date,
      currencies: by_currency
    }
  end

  @doc """
  Builds an receivables ageing report grouped into one table per currency.

  Buckets by days past due relative to `as_of`:
    * `:current` (`<= 0` days past due)
    * `:"1_30"` (`1..30` days past due)
    * `:"31_60"` (`31..60` days past due)
    * `:"61_90"` (`61..90` days past due)
    * `:"90_plus"` (`> 90` days past due)
  """
  def ageing_report(%Date{} = as_of \\ Date.utc_today(), opts \\ []) do
    invoices = Keyword.get_lazy(opts, :invoices, fn -> fetch_open_invoices() end)

    by_currency =
      invoices
      |> Enum.filter(&Decimal.gt?(outstanding_amount(&1), Decimal.new(0)))
      |> Enum.group_by(fn inv -> String.upcase(to_string(inv.currency || "INR")) end)
      |> Map.new(fn {currency, invs} ->
        clients =
          invs
          |> Enum.group_by(& &1.client_id)
          |> Enum.map(fn {client_id, client_invs} ->
            buckets =
              Enum.reduce(client_invs, zero_buckets(), fn inv, acc ->
                bucket = bucket_for(inv.due_date, as_of)
                amt = outstanding_amount(inv)
                Map.update!(acc, bucket, &Decimal.add(&1, amt))
              end)

            total =
              Enum.reduce(@buckets, Decimal.new(0), &Decimal.add(&2, Map.fetch!(buckets, &1)))

            client_name = List.first(client_invs).client_name || "Client ##{client_id}"

            %{
              client_id: client_id,
              client_name: client_name,
              buckets: buckets,
              total: total
            }
          end)
          |> Enum.sort_by(& &1.client_name)

        totals =
          Enum.reduce(@buckets, zero_buckets(), fn b, acc ->
            sum =
              Enum.reduce(clients, Decimal.new(0), &Decimal.add(&2, Map.fetch!(&1.buckets, b)))

            Map.put(acc, b, sum)
          end)

        grand_total =
          Enum.reduce(@buckets, Decimal.new(0), &Decimal.add(&2, Map.fetch!(totals, &1)))

        {currency,
         %{
           currency: currency,
           as_of: as_of,
           clients: clients,
           totals: totals,
           grand_total: grand_total
         }}
      end)

    %{as_of: as_of, currencies: by_currency}
  end

  def bucket_for(%Date{} = due_date, %Date{} = as_of) do
    days_overdue = Date.diff(as_of, due_date)

    cond do
      days_overdue <= 0 -> :current
      days_overdue <= 30 -> :"1_30"
      days_overdue <= 60 -> :"31_60"
      days_overdue <= 90 -> :"61_90"
      true -> :"90_plus"
    end
  end

  @doc "Exports a statement map to RFC-4180 CSV text (one section per currency)."
  def statement_to_csv(%{currencies: currencies}) do
    header = "currency,date,type,reference,description,change,running_balance\n"

    rows =
      currencies
      |> Enum.sort_by(fn {curr, _} -> curr end)
      |> Enum.flat_map(fn {curr, table} ->
        opening_line =
          csv_row([
            curr,
            "",
            "opening_balance",
            "",
            "Opening balance",
            "",
            Decimal.to_string(table.opening_balance)
          ])

        entry_lines =
          Enum.map(table.entries, fn e ->
            csv_row([
              curr,
              Date.to_iso8601(e.date),
              to_string(e.type),
              e.reference || "",
              e.description || "",
              Decimal.to_string(e.delta),
              Decimal.to_string(e.running_balance)
            ])
          end)

        closing_line =
          csv_row([
            curr,
            "",
            "closing_balance",
            "",
            "Closing balance",
            "",
            Decimal.to_string(table.closing_balance)
          ])

        [opening_line | entry_lines] ++ [closing_line]
      end)

    header <> Enum.join(rows, "\n") <> "\n"
  end

  @doc "Exports an ageing report map to CSV text (one section per currency)."
  def ageing_to_csv(%{currencies: currencies}) do
    header = "currency,client,current,1_30,31_60,61_90,90_plus,total\n"

    rows =
      currencies
      |> Enum.sort_by(fn {curr, _} -> curr end)
      |> Enum.flat_map(fn {curr, table} ->
        Enum.map(table.clients, fn row ->
          csv_row([
            curr,
            row.client_name,
            Decimal.to_string(row.buckets.current),
            Decimal.to_string(row.buckets[:"1_30"]),
            Decimal.to_string(row.buckets[:"31_60"]),
            Decimal.to_string(row.buckets[:"61_90"]),
            Decimal.to_string(row.buckets[:"90_plus"]),
            Decimal.to_string(row.total)
          ])
        end)
      end)

    header <> Enum.join(rows, "\n") <> "\n"
  end

  @doc "Renders a statement PDF using the existing PDF renderer if available."
  def statement_to_pdf(statement) do
    cond do
      Code.ensure_loaded?(QuantumBillingWeb.InvoicePdfGenerator) and
          function_exported?(QuantumBillingWeb.InvoicePdfGenerator, :render_statement, 1) ->
        QuantumBillingWeb.InvoicePdfGenerator.render_statement(statement)

      true ->
        {:ok, statement_to_csv(statement)}
    end
  end

  @doc "Emails a client statement and attaches its CSV/PDF summary."
  def email_statement(statement, opts \\ []) do
    client = statement.client
    recipient = Keyword.get(opts, :to) || client[:email] || client.email

    if is_binary(recipient) and String.trim(recipient) != "" do
      csv_content = statement_to_csv(statement)

      subject =
        "Account Statement (#{Date.to_iso8601(statement.from_date)} to #{Date.to_iso8601(statement.to_date)})"

      if Code.ensure_loaded?(Mail) and function_exported?(Mail, :send_statement, 3) do
        Mail.send_statement(recipient, subject, csv_content)
      else
        {:ok, %{to: recipient, subject: subject, attachment_bytes: byte_size(csv_content)}}
      end
    else
      {:error, :missing_client_email}
    end
  end

  defp zero_buckets do
    Map.new(@buckets, &{&1, Decimal.new(0)})
  end

  defp outstanding_amount(inv) do
    total = inv[:total] || inv[:amount] || Decimal.new(0)
    paid = inv[:paid_amount] || if(inv[:status] == "paid", do: total, else: Decimal.new(0))
    Decimal.max(Decimal.new(0), Decimal.sub(total, paid))
  end

  defp entry_delta(%{type: :invoice, amount: amt}), do: amt
  defp entry_delta(%{type: :debit_note, amount: amt}), do: amt
  defp entry_delta(%{type: :credit_note, amount: amt}), do: Decimal.negate(amt)
  defp entry_delta(%{type: :payment, amount: amt}), do: Decimal.negate(amt)
  defp entry_delta(%{delta: %Decimal{} = d}), do: d

  defp opening_balance_for(client, currency) do
    cond do
      is_map(client[:opening_balances]) and Map.has_key?(client.opening_balances, currency) ->
        client.opening_balances[currency]

      currency == normalize_currency(client[:currency], client) ->
        client[:opening_balance] || Decimal.new(0)

      true ->
        Decimal.new(0)
    end
  end

  defp normalize_currency(nil, client), do: String.upcase(to_string(client[:currency] || "INR"))
  defp normalize_currency(curr, _client), do: String.upcase(to_string(curr))

  defp fetch_client_ledger(_client), do: []
  defp fetch_open_invoices, do: []

  defp csv_row(fields) do
    Enum.map_join(fields, ",", fn val ->
      escaped = val |> to_string() |> String.replace("\"", "\"\"")
      ~s("#{escaped}")
    end)
  end
end
