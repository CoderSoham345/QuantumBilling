defmodule QuantumBilling.CatalogTest do
  use ExUnit.Case, async: true

  alias QuantumBilling.Catalog

  setup do
    scope = %{business: %{id: 77}, user: %{id: 9}}
    %{scope: scope}
  end

  test "creates, searches, archives, snapshots lines, and isolates edits from snapshots", %{
    scope: scope
  } do
    assert {:ok, prod} =
             Catalog.create_product(scope, %{
               "name" => "Cloud Advisory",
               "description" => "Monthly advisory hours",
               "kind" => "service",
               "hsn_sac" => "998313",
               "unit" => "HRS",
               "rate_minor" => 150_000,
               "gst_rate" => "18.0"
             })

    assert [found] = Catalog.list_products(scope, search: "998313")
    assert found.id == prod.id

    snap = Catalog.snapshot_for_line(prod)
    assert snap.rate_minor == 150_000
    assert snap.hsn_sac == "998313"

    assert {:ok, _updated} =
             Catalog.update_product(scope, prod, %{"rate_minor" => 250_000, "hsn_sac" => "998314"})

    # Existing snapshot remains unchanged after product update
    assert snap.rate_minor == 150_000
    assert snap.hsn_sac == "998313"

    assert {:ok, archived} = Catalog.archive_product(scope, prod)
    assert archived.archived_at != nil
    assert Catalog.list_products(scope) == []
    assert length(Catalog.list_products(scope, include_archived?: true)) == 1
  end

  test "imports products from CSV and round-trips backup/restore", %{scope: scope} do
    csv = """
    name,description,kind,hsn_sac,unit,rate_minor,gst_rate
    Widget A,Standard widget,goods,8471,NOS,5000,18
    """

    assert {:ok, %{imported: [imported], errors: []}} = Catalog.import_csv(scope, csv)
    assert imported.name == "Widget A"

    backup = Catalog.export_backup(scope)
    assert length(backup) == 1

    target_scope = %{business: %{id: 88}, user: %{id: 9}}
    assert {:ok, [restored]} = Catalog.restore_backup(target_scope, backup)
    assert restored.name == "Widget A"
    assert restored.business_id == 88
  end
end
