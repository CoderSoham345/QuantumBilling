defmodule QuantumBillingWeb.StripeWebhookController do
  use QuantumBillingWeb, :controller

  alias QuantumBilling.Businesses
  alias QuantumBilling.Payments
  alias QuantumBilling.Payments.StripeClient
  alias QuantumBilling.Repo
  alias QuantumBilling.Settings

  def create(conn, %{"slug" => slug}) do
    raw_body = conn.assigns[:raw_body] || ""
    signature = List.first(get_req_header(conn, "stripe-signature"))

    with %{} = business <- Businesses.get_by_slug(slug),
         {:ok, event} <- verify_and_decode(business, raw_body, signature) do
      Repo.with_business(business, fn ->
        case Payments.handle_stripe_event(event) do
          {:ok, _} -> send_resp(conn, 200, "ok")
          {:error, _} -> send_resp(conn, 500, "retry")
        end
      end)
    else
      nil -> send_resp(conn, 404, "not found")
      {:error, _} -> send_resp(conn, 401, "invalid signature")
    end
  end

  defp verify_and_decode(business, raw_body, signature) do
    Repo.with_business(business, fn ->
      org = Settings.get_organization()
      secret = org.stripe_webhook_secret || ""

      with :ok <- StripeClient.verify_signature(raw_body, signature, secret),
           {:ok, decoded} <- Jason.decode(raw_body) do
        {:ok, decoded}
      end
    end)
  end
end
