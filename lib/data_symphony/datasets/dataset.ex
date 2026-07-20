defmodule DataSymphony.Datasets.Dataset do
  @moduledoc """
  A parsed CSV upload.

  A dataset is immutable once accepted — re-uploading creates a new record
  (see `docs/03-domain-model.md`). The row stores the *shape* of the upload
  (header row, measured row/column counts, byte size) plus references to the
  raw and derived blobs; the cell bytes themselves live in blob storage, not
  the database.

  Both blob references point into `DataSymphony.BlobStorage` (the DB keeps only
  the reference string, never the bytes):

    * `original_blob_ref` — required pointer to the raw uploaded CSV. This is
      the durable source of truth: cells are opaque strings (no type
      inference, see `docs/adr/0005-integer-cells-and-row-order.md`), and every
      MidiSequence re-derives its integers from this file. Retaining it is what
      lets a dataset be re-mapped into new sequences without a re-upload.
    * `derived_blob_ref` — optional, regenerable cache of the per-cell integers
      derived from the raw CSV. It is `nil` until populated and is invalidated
      when a mapping strategy changes, since a different strategy yields
      different integers; it can always be rebuilt from `original_blob_ref`.

  `source` is a polymorphic embed carrying variant-specific provenance
  (`CSVSource` today; `WeatherSource`, `StockSource`, … on the roadmap).
  `source_type` is a denormalized discriminator column kept alongside the
  JSONB embed so that "all datasets of type X" queries stay cheap; it is
  derived from `source` in `changeset/2` rather than cast from params. It is an
  `Ecto.Enum` constrained to the known source types (`:csv` today; more join
  the list as roadmap variants land).
  """

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query
  import PolymorphicEmbed

  alias DataSymphony.Datasets.CSVSource

  @type t :: %__MODULE__{
          id: integer() | nil,
          source_type: :csv | nil,
          source: CSVSource.t() | nil,
          column_headers: [String.t()] | nil,
          row_count: non_neg_integer() | nil,
          column_count: non_neg_integer() | nil,
          byte_size: non_neg_integer() | nil,
          original_blob_ref: String.t() | nil,
          derived_blob_ref: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "datasets" do
    field :source_type, Ecto.Enum, values: [:csv]
    field :column_headers, {:array, :string}
    field :row_count, :integer
    field :column_count, :integer
    field :byte_size, :integer
    field :original_blob_ref, :string
    field :derived_blob_ref, :string

    polymorphic_embeds_one(:source,
      types: [
        csv: CSVSource
      ],
      on_type_not_found: :raise,
      on_replace: :update
    )

    timestamps(type: :utc_datetime)
  end

  @required_fields [
    :column_headers,
    :row_count,
    :column_count,
    :byte_size,
    :original_blob_ref
  ]
  @optional_fields [:derived_blob_ref]
  @all_fields @required_fields ++ @optional_fields

  @doc """
  Builds a changeset for a dataset.

  `source_type` is not cast — it is derived from the polymorphic `source`
  embed so the column can never drift out of sync with the embed's type.
  """
  @spec changeset(t() | Ecto.Schema.t(), map()) :: Ecto.Changeset.t()
  def changeset(dataset, params) do
    dataset
    |> cast(params, @all_fields)
    |> cast_polymorphic_embed(:source, required: true)
    |> put_source_type()
    |> validate_required(@required_fields)
    |> validate_number(:row_count, greater_than_or_equal_to: 0)
    |> validate_number(:column_count, greater_than_or_equal_to: 0)
    |> validate_number(:byte_size, greater_than_or_equal_to: 0)
  end

  @doc """
  Narrows a dataset query by a single field.

  The `:unset` sentinel is a no-op so callers can compose optional filters
  without branching; query building lives here rather than in the context.
  """
  @spec filter(Ecto.Queryable.t(), atom(), term()) :: Ecto.Query.t()
  def filter(query, _field, :unset), do: query

  def filter(query, :id, id), do: from(d in query, where: d.id == ^id)

  def filter(query, :source_type, source_type),
    do: from(d in query, where: d.source_type == ^source_type)

  @doc """
  Orders a dataset query.

  Accepts a single `{direction, field}` tuple or a keyword list of them (e.g.
  `[desc: :inserted_at, desc: :id]`) for stable multi-column ordering. `:unset`
  leaves the query untouched.
  """
  @spec sort(Ecto.Queryable.t(), {:asc | :desc, atom()} | [{:asc | :desc, atom()}] | :unset) ::
          Ecto.Query.t()
  def sort(query, :unset), do: query

  def sort(query, order) when is_list(order), do: from(d in query, order_by: ^order)

  def sort(query, {direction, field}),
    do: from(d in query, order_by: [{^direction, field(d, ^field)}])

  @doc """
  Caps the number of rows a dataset query returns; `:unset` leaves it uncapped.
  """
  @spec limit(Ecto.Queryable.t(), non_neg_integer() | :unset) :: Ecto.Query.t()
  def limit(query, :unset), do: query

  def limit(query, count), do: from(d in query, limit: ^count)

  # Mirror the embed's type onto the queryable `source_type` column.
  defp put_source_type(changeset) do
    case get_field(changeset, :source) do
      %module{} ->
        type = get_polymorphic_type(__MODULE__, :source, module)
        put_change(changeset, :source_type, type)

      _ ->
        changeset
    end
  end
end
