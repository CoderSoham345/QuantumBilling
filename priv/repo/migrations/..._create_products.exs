defmodule QuantumBilling.Repo.Migrations.CreateProducts do
  use Ecto.Migration

  def change do
    create table(:products) do
      add :business_id, references(:businesses, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :description, :text
      add :kind, :string, null: false, default: "goods"
      add :hsn_sac, :string
      add :unit, :string, null: false, default: "NOS"
      add :rate_minor, :integer, null: false, default: 0
      add :gst_rate, :decimal
      add :vat_category, :string
      add :archived_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:products, [:business_id, :name])
    create index(:products, [:business_id, :hsn_sac])
    create index(:products, [:business_id, :archived_at])
  end
end
