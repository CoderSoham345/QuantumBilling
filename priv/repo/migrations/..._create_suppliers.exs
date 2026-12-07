defmodule QuantumBilling.Repo.Migrations.CreateSuppliers do
  use Ecto.Migration

  def change do
    create table(:suppliers) do
      add :business_id, references(:businesses, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :gstin, :string
      add :tax_id, :string
      add :email, :string
      add :phone, :string
      add :address, :text
      add :notes, :text
      add :deleted_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:suppliers, [:business_id])
    create index(:suppliers, [:business_id, :deleted_at])
  end
end
