defmodule QuantumBillingWeb.SupplierLive do
  use QuantumBillingWeb, :live_view

  alias QuantumBilling.Purchasing
  alias QuantumBilling.Purchasing.Supplier

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    is_owner? = Map.get(scope, :role) in [:owner, "owner"]

    {:ok,
     socket
     |> assign(:page_title, "Suppliers")
     |> assign(:is_owner?, is_owner?)
     |> assign(:form, to_form(Purchasing.change_supplier(%Supplier{})))
     |> assign(:editing_id, nil)
     |> reload_suppliers()}
  end

  @impl true
  def handle_event("save", %{"supplier" => params}, socket) do
    scope = socket.assigns.current_scope

    result =
      case socket.assigns.editing_id do
        nil ->
          Purchasing.create_supplier(scope, params)

        id ->
          supplier = Purchasing.get_supplier!(scope, id)
          Purchasing.update_supplier(scope, supplier, params)
      end

    case result do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:editing_id, nil)
         |> assign(:form, to_form(Purchasing.change_supplier(%Supplier{})))
         |> put_flash(:info, "Supplier saved.")
         |> reload_suppliers()}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "You do not have permission for this action.")}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    supplier = Purchasing.get_supplier!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(:editing_id, supplier.id)
     |> assign(:form, to_form(Purchasing.change_supplier(supplier)))}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    supplier = Purchasing.get_supplier!(socket.assigns.current_scope, id)

    case Purchasing.delete_supplier(socket.assigns.current_scope, supplier) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Supplier moved to Bin.") |> reload_suppliers()}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only owners can delete suppliers.")}
    end
  end

  def handle_event("restore", %{"id" => id}, socket) do
    supplier = Purchasing.get_supplier!(socket.assigns.current_scope, id)

    case Purchasing.restore_supplier(socket.assigns.current_scope, supplier) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Supplier restored.") |> reload_suppliers()}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only owners can restore suppliers.")}
    end
  end

  defp reload_suppliers(socket) do
    scope = socket.assigns.current_scope

    socket
    |> assign(:suppliers, Purchasing.list_suppliers(scope))
    |> assign(:trashed_suppliers, Purchasing.list_deleted_suppliers(scope))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <h1 class="text-2xl font-semibold">Suppliers</h1>
      
      <.form
        for={@form}
        id="supplier-form"
        phx-submit="save"
        class="grid grid-cols-1 gap-3 md:grid-cols-4"
      >
        <.input field={@form[:name]} label="Supplier Name" required />
        <.input field={@form[:gstin]} label="GSTIN" />
        <.input field={@form[:tax_id]} label="Tax ID / VAT" />
        <.input field={@form[:email]} label="Email" /> <.input field={@form[:phone]} label="Phone" />
        <.input field={@form[:address]} label="Address" />
        <.input field={@form[:notes]} label="Notes" />
        <div class="flex items-end">
          <button type="submit" class="btn btn-primary">
            {if @editing_id, do: "Update Supplier", else: "Add Supplier"}
          </button>
        </div>
      </.form>
      
      <div class="overflow-x-auto rounded border">
        <table class="table w-full">
          <thead>
            <tr>
              <th>Name</th>
              
              <th>GSTIN / Tax ID</th>
              
              <th>Email</th>
              
              <th>Actions</th>
            </tr>
          </thead>
          
          <tbody>
            <tr :for={s <- @suppliers} id={"supplier-#{s.id}"}>
              <td>{s.name}</td>
              
              <td>{s.gstin || s.tax_id}</td>
              
              <td>{s.email}</td>
              
              <td class="flex gap-2">
                <button type="button" phx-click="edit" phx-value-id={s.id} class="btn btn-xs">Edit</button>
                <button
                  :if={@is_owner?}
                  type="button"
                  phx-click="delete"
                  phx-value-id={s.id}
                  class="btn btn-xs btn-error"
                >
                  Delete
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      
      <div :if={@is_owner? and @trashed_suppliers != []} class="space-y-2">
        <h2 class="text-lg font-medium">Bin (Deleted Suppliers)</h2>
        
        <div
          :for={s <- @trashed_suppliers}
          class="flex items-center justify-between rounded border p-2"
        >
          <span>{s.name}</span>
          <button type="button" phx-click="restore" phx-value-id={s.id} class="btn btn-xs">Restore</button>
        </div>
      </div>
    </div>
    """
  end
end
