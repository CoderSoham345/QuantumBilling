defmodule QuantumBillingWeb.Api.ProductController do
  use QuantumBillingWeb, :controller

  alias QuantumBilling.Catalog
  alias QuantumBilling.Catalog.Product

  def index(conn, params) do
    with :ok <- require_scope(conn, "products:read") do
      products = Catalog.list_products(conn.assigns.current_scope, search: params["q"])
      json(conn, %{data: Enum.map(products, &serialize/1)})
    end
  end

  def show(conn, %{"id" => id}) do
    with :ok <- require_scope(conn, "products:read") do
      product = Catalog.get_product!(conn.assigns.current_scope, id)
      json(conn, %{data: serialize(product)})
    end
  end

  def create(conn, %{"product" => params}) do
    with :ok <- require_scope(conn, "products:write"),
         {:ok, product} <- Catalog.create_product(conn.assigns.current_scope, params) do
      conn |> put_status(:created) |> json(%{data: serialize(product)})
    else
      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> json(%{error: "forbidden"})

      {:error, cs} ->
        conn |> put_status(:unprocessable_entity) |> json(%{errors: format_errors(cs)})
    end
  end

  def update(conn, %{"id" => id, "product" => params}) do
    with :ok <- require_scope(conn, "products:write") do
      product = Catalog.get_product!(conn.assigns.current_scope, id)

      case Catalog.update_product(conn.assigns.current_scope, product, params) do
        {:ok, updated} ->
          json(conn, %{data: serialize(updated)})

        {:error, cs} ->
          conn |> put_status(:unprocessable_entity) |> json(%{errors: format_errors(cs)})
      end
    end
  end

  def delete(conn, %{"id" => id}) do
    with :ok <- require_scope(conn, "products:write") do
      product = Catalog.get_product!(conn.assigns.current_scope, id)
      {:ok, _} = Catalog.archive_product(conn.assigns.current_scope, product)
      send_resp(conn, :no_content, "")
    end
  end

  def archive(conn, %{"id" => id}) do
    with :ok <- require_scope(conn, "products:write") do
      product = Catalog.get_product!(conn.assigns.current_scope, id)
      {:ok, archived} = Catalog.archive_product(conn.assigns.current_scope, product)
      json(conn, %{data: serialize(archived)})
    end
  end

  defp require_scope(conn, required) do
    scopes = conn.assigns[:api_token_scopes] || conn.assigns[:scopes] || []

    if required in scopes or "*" in scopes or "products:*" in scopes do
      :ok
    else
      {:error, :forbidden}
      |> then(fn {:error, :forbidden} ->
        send_resp(conn, 403, Jason.encode!(%{error: "insufficient_scope", scope: required}))
        {:error, :halted}
      end)
    end
  end

  defp serialize(%Product{} = p) do
    %{
      id: p.id,
      name: p.name,
      description: p.description,
      kind: p.kind,
      hsn_sac: p.hsn_sac,
      unit: p.unit,
      rate_minor: p.rate_minor,
      gst_rate: p.gst_rate,
      vat_category: p.vat_category,
      archived_at: p.archived_at
    }
  end

  defp format_errors(cs) do
    Ecto.Changeset.traverse_errors(cs, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc -> String.replace(acc, "%{#{k}}", to_string(v)) end)
    end)
  end
end
