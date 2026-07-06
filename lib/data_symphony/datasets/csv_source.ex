defmodule DataSymphony.Datasets.CSVSource do
  @moduledoc """
  Source metadata for a dataset ingested from an uploaded CSV file.

  This is one variant of the polymorphic `source` embed on
  `DataSymphony.Datasets.Dataset` (see `docs/03-domain-model.md`). It captures
  where the upload came from — the user's original filename and when it was
  uploaded — separate from the parsed shape of the data (headers, counts)
  which lives on the dataset row itself.

  Future source variants (`WeatherSource`, `StockSource`, …) will sit alongside
  this one under the same embed. Each variant exposes `default_mapping/1`,
  returning a sensible starting mapping for its known columns (see
  `docs/03-domain-model.md` and `docs/adr/0004-mapping-embedded-on-midi-sequence.md`).
  For a CSV upload the "known columns" are the dataset's parsed header row, so
  `default_mapping/1` takes those headers and derives the mapping from them.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{
          original_filename: String.t() | nil,
          uploaded_at: DateTime.t() | nil
        }

  @typedoc """
  A starting mapping value object, matching the embedded mapping shape carried
  by a `MidiSequence` (see `docs/03-domain-model.md`). `columns` maps each CSV
  header to its per-column `role`/`strategy`/range configuration.
  """
  @type mapping :: %{
          tempo_bpm: pos_integer(),
          scale: String.t(),
          quantize: String.t(),
          columns: %{optional(String.t()) => column_mapping()}
        }

  @type column_mapping :: %{
          required(:role) => String.t(),
          optional(:strategy) => String.t(),
          optional(:min) => integer(),
          optional(:max) => integer()
        }

  @primary_key false
  embedded_schema do
    field :original_filename, :string
    field :uploaded_at, :utc_datetime
  end

  @required_fields [:original_filename, :uploaded_at]

  # Global mapping defaults, mirroring the canonical example in
  # docs/03-domain-model.md. The user overrides these per-sequence in the UI.
  @default_tempo_bpm 120
  @default_scale "major"
  @default_quantize "1/16"

  # Roles are assigned to the leading columns in header order; any further
  # columns start out unassigned (ignored) until the user maps them.
  @default_role_specs [
    %{role: "pitch", strategy: "linear", min: 0, max: 127},
    %{role: "velocity", strategy: "linear", min: 0, max: 127},
    %{role: "duration", strategy: "string_sum", min: 100, max: 800}
  ]

  @doc """
  Builds a changeset for a CSV source embed.
  """
  @spec changeset(t() | Ecto.Schema.t(), map()) :: Ecto.Changeset.t()
  def changeset(source, params) do
    source
    |> cast(params, @required_fields)
    |> validate_required(@required_fields)
  end

  @doc """
  Returns a sensible starting mapping for a CSV dataset from its column headers.

  The leading headers are assigned the `pitch`, `velocity`, and `duration`
  roles (in that order) with strategies and ranges from the documented default
  mapping; any remaining headers start out `"unassigned"` (ignored) so the user
  can map them in the UI. Global `tempo_bpm`, `scale`, and `quantize` defaults
  are always included, so an empty header list still yields a usable mapping.
  """
  @spec default_mapping([String.t()]) :: mapping()
  def default_mapping(column_headers) when is_list(column_headers) do
    columns =
      column_headers
      |> Enum.with_index()
      |> Map.new(fn {header, index} ->
        {header, column_mapping_at(index)}
      end)

    %{
      tempo_bpm: @default_tempo_bpm,
      scale: @default_scale,
      quantize: @default_quantize,
      columns: columns
    }
  end

  defp column_mapping_at(index) do
    case Enum.at(@default_role_specs, index) do
      nil -> %{role: "unassigned"}
      spec -> spec
    end
  end
end
