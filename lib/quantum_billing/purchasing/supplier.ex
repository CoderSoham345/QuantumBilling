defmodule QuantumBilling.Purchasing.Supplier do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :id, autogenerate: true}
  @foreign_key_type :id

  schema "suppliers" do
    field :business_id, :integer
    field :name, :string
    field :gstin, :string
    field :tax_id, :string
    field :email, :string
    field :phone, :string
    field :address, :string
    field :notes, :string
    field :deleted_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @required ~w(business_id name)a
  @optional ~w(gstin tax_id email phone address notes deleted_at)a

  def changeset(supplier, attrs) do
    supplier
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
    |> update_change(:name, &String.trim/1)
    |> update_change(:gstin, &normalize_upper/1)
    |> update_change(:tax_id, &normalize_upper/1)
    |> validate_length(:name, min: 1, max: 160)
    |> validate_length(:gstin, max: 20)
    |> validate_length(:tax_id, max: 40)
  end

  defp normalize_upper(nil), do: nil
  defp normalize_upper(val), do: val |> String.trim() |> String.upcase()
end
