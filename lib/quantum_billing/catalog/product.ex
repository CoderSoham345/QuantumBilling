defmodule QuantumBilling.Catalog.Product do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :id, autogenerate: true}
  @foreign_key_type :id

  @kinds ~w(goods service)

  schema "products" do
    field :business_id, :integer
    field :name, :string
    field :description, :string
    field :kind, :string, default: "goods"
    field :hsn_sac, :string
    field :unit, :string, default: "NOS"
    field :rate_minor, :integer, default: 0
    field :gst_rate, :decimal
    field :vat_category, :string
    field :archived_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @required ~w(business_id name kind unit rate_minor)a
  @optional ~w(description hsn_sac gst_rate vat_category archived_at)a

  def changeset(product, attrs) do
    product
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
    |> update_change(:name, &String.trim/1)
    |> update_change(:kind, &normalize_kind/1)
    |> update_change(:hsn_sac, &normalize_code/1)
    |> update_change(:unit, &normalize_code/1)
    |> validate_inclusion(:kind, @kinds)
    |> validate_number(:rate_minor, greater_than_or_equal_to: 0)
    |> validate_length(:name, min: 1, max: 180)
  end

  defp normalize_kind(nil), do: "goods"
  defp normalize_kind(val), do: val |> to_string() |> String.trim() |> String.downcase()

  defp normalize_code(nil), do: nil
  defp normalize_code(val), do: val |> to_string() |> String.trim() |> String.upcase()
end
