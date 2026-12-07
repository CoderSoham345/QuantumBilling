defmodule QuantumBillingWeb.Api.SupplierController do
  use QuantumBillingWeb, :controller

  alias QuantumBilling.Purchasing
  alias QuantumBilling.Purchasing.Supplier

  action_fallback QuantumBillingWeb.FallbackController

  def index(conn, _params) do
    suppliers = Purchasing.list_suppliers(conn.assigns.current_scope)
    json(conn, %{data: Enum.map(suppliers, &serialize/1)})
  end

  def show(conn, %{"id" => id}) do
    supplier = Purchasing.get_supplier!(conn.assigns.current_scope, id)
    json(conn, %{data: serialize(supplier)})
  end

  def create(conn, %{"supplier" => params}) do
    case Purchasing.create_supplier(conn.assigns.current_scope, params) do
      {:ok, supplier} ->
        conn
        |> put_status(:created)
        |> json(%{data: serialize(supplier)})

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> json(%{error: "forbidden"})

      {:error, changeset} ->
        conn |> put_status(:unprocessable_entity) |> json(%{errors: format_errors(changeset)})
    end
  end

  def update(conn, %{"id" => id, "supplier" => params}) do
    supplier = Purchasing.get_supplier!(conn.assigns.current_scope, id)

    case Purchasing.update_supplier(conn.assigns.current_scope, supplier, params) do
      {:ok, updated} ->
        json(conn, %{data: serialize(updated)})

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> json(%{error: "forbidden"})

      {:error, changeset} ->
        conn |> put_status(:unprocessable_entity) |> json(%{errors: format_errors(changeset)})
    end
  end

  def delete(conn, %{"id" => id}) do
    supplier = Purchasing.get_supplier!(conn.assigns.current_scope, id)

    case Purchasing.delete_supplier(conn.assigns.current_scope, supplier) do
      {:ok, _} -> send_resp(conn, :no_content, "")
      {:error, :forbidden} -> conn |> put_status(:forbidden) |> json(%{error: "forbidden"})
    end
  end

  def restore(conn, %{"id" => id}) do
    supplier = Purchasing.get_supplier!(conn.assigns.current_scope, id)

    case Purchasing.restore_supplier(conn.assigns.current_scope, supplier) do
      {:ok, restored} -> json(conn, %{data: serialize(restored)})
      {:error, :forbidden} -> conn |> put_status(:forbidden) |> json(%{error: "forbidden"})
    end
  end

  defp serialize(%Supplier{} = s) do
    %{
      id: s.id,
      name: s.name,
      gstin: s.gstin,
      tax_id: s.tax_id,
      email: s.email,
      phone: s.phone,
      address: s.address,
      notes: s.notes,
      deleted_at: s.deleted_at
    }
  end

  defp format_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc -> String.replace(acc, "%{#{k}}", to_string(v)) end)
    end)
  end
end
