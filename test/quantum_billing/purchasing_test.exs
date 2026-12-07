defmodule QuantumBilling.PurchasingTest do
  use QuantumBilling.DataCase, async: true

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.Purchasing

  setup do
    business = %{id: 101}
    owner_scope = %Scope{user: %{id: 1}, business: business, role: :owner}
    staff_scope = %Scope{user: %{id: 2}, business: business, role: :staff}
    %{owner_scope: owner_scope, staff_scope: staff_scope}
  end

  test "staff can create and update suppliers, while only owner can delete and restore", %{
    owner_scope: owner,
    staff_scope: staff
  } do
    assert {:ok, supplier} =
             Purchasing.create_supplier(staff, %{
               "name" => "Acme Supplies",
               "gstin" => "27aabca1234a1z5"
             })

    assert supplier.gstin == "27AABCA1234A1Z5"

    assert {:ok, _} =
             Purchasing.update_supplier(staff, supplier, %{"email" => "billing@acme.example"})

    assert {:error, :forbidden} = Purchasing.delete_supplier(staff, supplier)
    assert {:ok, trashed} = Purchasing.delete_supplier(owner, supplier)
    assert trashed.deleted_at != nil
    assert Purchasing.list_suppliers(staff) == []
    assert length(Purchasing.list_deleted_suppliers(owner)) == 1

    assert {:ok, restored} = Purchasing.restore_supplier(owner, trashed)
    assert is_nil(restored.deleted_at)
  end
end
