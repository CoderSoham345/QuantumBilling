defmodule QuantumBilling.Purchasing do
  @moduledoc """
  Suppliers and purchasing records scoped to a business, with RBAC,
  Bin soft-delete, audit logging, and backup/restore helpers.
  """

  import Ecto.Query, warn: false

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.Audit
  alias QuantumBilling.Purchasing.Supplier
  alias QuantumBilling.Repo

  def list_suppliers(%Scope{} = scope, opts \\ []) do
    include_deleted? = Keyword.get(opts, :include_deleted?, false)

    with_business(scope, fn business_id ->
      query =
        from s in Supplier,
          where: s.business_id == ^business_id,
          order_by: [asc: s.name, asc: s.id]

      query =
        if include_deleted? do
          query
        else
          where(query, [s], is_nil(s.deleted_at))
        end

      Repo.all(query)
    end)
  end

  def list_deleted_suppliers(%Scope{} = scope) do
    with_business(scope, fn business_id ->
      from(s in Supplier,
        where: s.business_id == ^business_id and not is_nil(s.deleted_at),
        order_by: [desc: s.deleted_at, asc: s.id]
      )
      |> Repo.all()
    end)
  end

  def get_supplier!(%Scope{} = scope, id) do
    with_business(scope, fn business_id ->
      Repo.get_by!(Supplier, id: id, business_id: business_id)
    end)
  end

  def change_supplier(%Supplier{} = supplier \\ %Supplier{}, attrs \\ %{}) do
    Supplier.changeset(supplier, attrs)
  end

  def create_supplier(%Scope{} = scope, attrs) do
    with :ok <- authorize_write(scope),
         {:ok, business_id} <- business_id(scope) do
      merged = Map.put(attrs, "business_id", business_id)

      %Supplier{}
      |> Supplier.changeset(merged)
      |> Repo.insert()
      |> tap_audit(scope, "supplier_created")
    end
  end

  def update_supplier(%Scope{} = scope, %Supplier{} = supplier, attrs) do
    with :ok <- authorize_write(scope),
         :ok <- ensure_same_business(scope, supplier) do
      supplier
      |> Supplier.changeset(Map.delete(attrs, "business_id"))
      |> Repo.update()
      |> tap_audit(scope, "supplier_updated")
    end
  end

  @doc """
  Moves a supplier to the Bin (soft-delete). Restricted to business owners.
  """
  def delete_supplier(%Scope{} = scope, %Supplier{} = supplier) do
    with :ok <- authorize_owner(scope),
         :ok <- ensure_same_business(scope, supplier) do
      supplier
      |> Ecto.Changeset.change(%{deleted_at: DateTime.utc_now(:second)})
      |> Repo.update()
      |> tap_audit(scope, "supplier_trashed")
    end
  end

  @doc """
  Restores a soft-deleted supplier from the Bin. Restricted to business owners.
  """
  def restore_supplier(%Scope{} = scope, %Supplier{} = supplier) do
    with :ok <- authorize_owner(scope),
         :ok <- ensure_same_business(scope, supplier) do
      supplier
      |> Ecto.Changeset.change(%{deleted_at: nil})
      |> Repo.update()
      |> tap_audit(scope, "supplier_restored")
    end
  end

  def export_suppliers(%Scope{} = scope) do
    list_suppliers(scope, include_deleted?: true)
    |> Enum.map(fn s ->
      %{
        "name" => s.name,
        "gstin" => s.gstin,
        "tax_id" => s.tax_id,
        "email" => s.email,
        "phone" => s.phone,
        "address" => s.address,
        "notes" => s.notes,
        "deleted_at" => s.deleted_at && DateTime.to_iso8601(s.deleted_at)
      }
    end)
  end

  def import_suppliers(%Scope{} = scope, rows) when is_list(rows) do
    with :ok <- authorize_owner(scope),
         {:ok, business_id} <- business_id(scope) do
      Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, acc} ->
        deleted_at =
          case row["deleted_at"] do
            nil ->
              nil

            str when is_binary(str) ->
              case DateTime.from_iso8601(str) do
                {:ok, dt, _} -> dt
                _ -> nil
              end

            _ ->
              nil
          end

        attrs = %{
          "business_id" => business_id,
          "name" => row["name"],
          "gstin" => row["gstin"],
          "tax_id" => row["tax_id"],
          "email" => row["email"],
          "phone" => row["phone"],
          "address" => row["address"],
          "notes" => row["notes"],
          "deleted_at" => deleted_at
        }

        case %Supplier{} |> Supplier.changeset(attrs) |> Repo.insert() do
          {:ok, created} -> {:cont, {:ok, [created | acc]}}
          {:error, cs} -> {:halt, {:error, cs}}
        end
      end)
      |> case do
        {:ok, list} -> {:ok, Enum.reverse(list)}
        error -> error
      end
    end
  end

  defp authorize_write(%Scope{role: role}) when role in [:owner, :staff, "owner", "staff"],
    do: :ok

  defp authorize_write(_), do: {:error, :forbidden}

  defp authorize_owner(%Scope{role: role}) when role in [:owner, "owner"], do: :ok
  defp authorize_owner(_), do: {:error, :forbidden}

  defp ensure_same_business(%Scope{business: %{id: bid}}, %Supplier{business_id: bid}), do: :ok
  defp ensure_same_business(_, _), do: {:error, :not_found}

  defp business_id(%Scope{business: %{id: id}}), do: {:ok, id}
  defp business_id(_), do: {:error, :no_business}

  defp with_business(%Scope{business: %{id: bid}}, fun) do
    if function_exported?(Repo, :with_business, 2) do
      Repo.with_business(%{id: bid}, fn -> fun.(bid) end)
    else
      fun.(bid)
    end
  end

  defp tap_audit({:ok, %Supplier{} = supplier} = res, %Scope{} = scope, action) do
    if Code.ensure_loaded?(Audit) and function_exported?(Audit, :log_event, 3) do
      Audit.log_event(action, "Supplier", %{
        entity_id: supplier.id,
        user_id: scope.user && scope.user.id,
        business_id: supplier.business_id,
        details: %{name: supplier.name}
      })
    end

    res
  end

  defp tap_audit(other, _scope, _action), do: other
end
