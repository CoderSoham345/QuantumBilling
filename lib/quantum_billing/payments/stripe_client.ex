defmodule QuantumBilling.Payments.StripeClient do
  @moduledoc """
  Minimal Stripe API and webhook signature helper built on `Req`.
  """

  @api_base "https://api.stripe.com/v1"
  @three_decimal_currencies ~w(KWD BHD OMR)
  @zero_decimal_currencies ~w(BIF CLP DJF GNF JPY KMF KRW MGA PYG RWF UGX VND VUV XAF XOF XPF)
  @default_tolerance_seconds 300

  @doc """
  Converts a `Decimal` major-unit amount into Stripe integer minor units.

  For three-decimal currencies (`KWD`, `BHD`, `OMR`), multiplies by 1,000 and
  rounds to the nearest 10 minor units so the last digit is `0`, per Stripe's rule.
  """
  def to_minor_units(%Decimal{} = amount, currency) do
    code = currency |> to_string() |> String.trim() |> String.upcase()

    cond do
      code in @three_decimal_currencies ->
        raw =
          amount
          |> Decimal.mult(Decimal.new(1_000))
          |> Decimal.round(0)
          |> Decimal.to_integer()

        div(raw + 5, 10) * 10

      code in @zero_decimal_currencies ->
        amount
        |> Decimal.round(0)
        |> Decimal.to_integer()

      true ->
        amount
        |> Decimal.mult(Decimal.new(100))
        |> Decimal.round(0)
        |> Decimal.to_integer()
    end
  end

  @doc """
  Creates a Stripe Checkout Session for an invoice's outstanding balance.

  Accepts `:req_options` (such as `plug: {Req.Test, ...}`) for test stubbing.
  """
  def create_checkout_session(secret_key, params, opts \\ []) when is_binary(secret_key) do
    amount_minor = to_minor_units(params.amount, params.currency)
    currency_lower = params.currency |> to_string() |> String.trim() |> String.downcase()

    form = [
      {"mode", "payment"},
      {"success_url", params.success_url},
      {"cancel_url", params.cancel_url},
      {"client_reference_id", to_string(params.invoice_id)},
      {"line_items[0][quantity]", "1"},
      {"line_items[0][price_data][currency]", currency_lower},
      {"line_items[0][price_data][unit_amount]", Integer.to_string(amount_minor)},
      {"line_items[0][price_data][product_data][name]", params.description},
      {"metadata[invoice_id]", to_string(params.invoice_id)},
      {"metadata[business_slug]", to_string(params.business_slug)}
    ]

    form =
      if params[:customer_email] && params[:customer_email] != "" do
        [{"customer_email", params.customer_email} | form]
      else
        form
      end

    req_opts =
      Keyword.merge(
        [
          url: "#{@api_base}/checkout/sessions",
          auth: {:bearer, secret_key},
          form: form
        ],
        Keyword.get(opts, :req_options, [])
      )

    case Req.post(req_opts) do
      {:ok, %Req.Response{status: status, body: %{"id" => id, "url" => url}}}
      when status in 200..299 and is_binary(url) ->
        {:ok, %{id: id, url: url}}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:stripe_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Verifies a `Stripe-Signature` header against `raw_body` and `webhook_secret`.
  """
  def verify_signature(raw_body, signature_header, webhook_secret, opts \\ [])
      when is_binary(raw_body) and is_binary(webhook_secret) do
    tolerance = Keyword.get(opts, :tolerance_seconds, @default_tolerance_seconds)
    now = Keyword.get(opts, :now, System.system_time(:second))

    with true <- byte_size(String.trim(webhook_secret)) > 0,
         {:ok, timestamp, signatures} <- parse_signature_header(signature_header),
         :ok <- check_timestamp(timestamp, now, tolerance),
         expected <- compute_v1(timestamp, raw_body, webhook_secret),
         true <- Enum.any?(signatures, &Plug.Crypto.secure_compare(&1, expected)) do
      :ok
    else
      _ -> {:error, :invalid_signature}
    end
  end

  defp parse_signature_header(header) when is_binary(header) do
    pairs =
      header
      |> String.split(",", trim: true)
      |> Enum.reduce(%{}, fn part, acc ->
        case String.split(String.trim(part), "=", parts: 2) do
          ["t", ts] -> Map.put(acc, :t, ts)
          ["v1", sig] -> Map.update(acc, :v1, [sig], &[sig | &1])
          _ -> acc
        end
      end)

    with ts_str when is_binary(ts_str) <- Map.get(pairs, :t),
         {ts, ""} <- Integer.parse(ts_str),
         [_ | _] = sigs <- Map.get(pairs, :v1, []) do
      {:ok, ts, sigs}
    else
      _ -> {:error, :malformed_header}
    end
  end

  defp parse_signature_header(_), do: {:error, :missing_header}

  defp check_timestamp(timestamp, now, tolerance) do
    if abs(now - timestamp) <= tolerance, do: :ok, else: {:error, :timestamp_out_of_range}
  end

  defp compute_v1(timestamp, raw_body, webhook_secret) do
    :crypto.mac(:hmac, :sha256, webhook_secret, "#{timestamp}.#{raw_body}")
    |> Base.encode16(case: :lower)
  end
end
