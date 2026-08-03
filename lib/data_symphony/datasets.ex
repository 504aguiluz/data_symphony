defmodule DataSymphony.Datasets do
  @moduledoc """
  The datasets domain boundary.

  This context is the *only* entry point callers use to persist and read
  datasets — LiveViews and other contexts go through these functions rather
  than touching `DataSymphony.Datasets.Dataset` or `Repo` directly (see
  `docs/09-style-and-architecture-guidelines.md`). It owns the polymorphic
  `source` embed round-trip: `create/1` casts and validates the embed before it
  is persisted, and reads load it back as its concrete variant struct.

  Query shaping (filtering, ordering, limiting) lives on the `Dataset` schema;
  this module only orchestrates persistence and composes those helpers via
  `query/1`.
  """

  alias DataSymphony.BlobStorage
  alias DataSymphony.Datasets.Dataset
  alias DataSymphony.Datasets.DatasetParser
  alias DataSymphony.Repo

  # Default number of datasets returned by `list_recent/1` when the caller does
  # not specify a limit. Callers can override or lift the cap via `:limit`.
  @default_recent_limit 20

  # Default number of data rows returned by `preview/2`. Callers can override
  # via `:limit`.
  @default_preview_rows 20

  @doc """
  Builds a dataset queryable from options, delegating shaping to the schema.

  Supported options: `:id`, `:source_type`, `:sort` (`{direction, field}`), and
  `:limit`. Omitted options default to the `:unset` sentinel, which the schema
  helpers treat as a no-op.
  """
  @spec query(keyword()) :: Ecto.Query.t()
  def query(opts \\ []) do
    id = Keyword.get(opts, :id, :unset)
    source_type = Keyword.get(opts, :source_type, :unset)
    sort = Keyword.get(opts, :sort, :unset)
    limit = Keyword.get(opts, :limit, :unset)

    Dataset
    |> Dataset.filter(:id, id)
    |> Dataset.filter(:source_type, source_type)
    |> Dataset.sort(sort)
    |> Dataset.limit(limit)
  end

  @doc """
  Fetches a dataset by id, returning `nil` when none exists.
  """
  @spec get(integer()) :: Dataset.t() | nil
  def get(id), do: Repo.get(Dataset, id)

  @doc """
  Fetches a dataset by id, raising `Ecto.NoResultsError` when none exists.
  """
  @spec get!(integer()) :: Dataset.t()
  def get!(id), do: Repo.get!(Dataset, id)

  @doc """
  Fetches a dataset by id as a tuple, for use in `with` chains.
  """
  @spec fetch(integer()) :: {:ok, Dataset.t()} | {:error, :not_found}
  def fetch(id) do
    case get(id) do
      nil -> {:error, :not_found}
      %Dataset{} = dataset -> {:ok, dataset}
    end
  end

  @doc """
  Lists the most recently inserted datasets, newest first.

  Ordering is by `inserted_at` descending, with `id` descending as a stable
  tiebreaker so rows inserted within the same second still return in a
  deterministic, insertion order.

  Options:

    * `:limit` — maximum number of rows to return (defaults to
      `#{@default_recent_limit}`; pass `:unset` to return all).
  """
  @spec list_recent(keyword()) :: [Dataset.t()]
  def list_recent(opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_recent_limit)

    [sort: [desc: :inserted_at, desc: :id], limit: limit]
    |> query()
    |> Repo.all()
  end

  @doc """
  Reads a preview of a dataset's rows, streamed from blob storage.

  Streams the raw CSV at `dataset.original_blob_ref` and returns the first
  `:limit` data rows (default `#{@default_preview_rows}`) as lists of field
  strings, reusing `DatasetParser` so the preview matches how the file was
  parsed. Only enough of the blob to satisfy the limit is read.

  Returns `{:error, :not_found}` when the blob is missing and `{:error, reason}`
  when it is otherwise unreadable, so callers can degrade gracefully rather than
  crash. Headers and counts come from the dataset row itself and need no read.

  Options:

    * `:limit` — maximum number of data rows to return (defaults to
      `#{@default_preview_rows}`).
  """
  @spec preview(Dataset.t(), keyword()) :: {:ok, [[String.t()]]} | {:error, term()}
  def preview(%Dataset{} = dataset, opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_preview_rows)

    case BlobStorage.stream(dataset.original_blob_ref) do
      {:ok, lines} -> {:ok, DatasetParser.preview(lines, limit)}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Creates a dataset from the given attributes.

  Runs the attributes — including the polymorphic `source` embed — through
  `Dataset.changeset/2`, so invalid source data is rejected before it can be
  persisted.
  """
  @spec create(map()) :: {:ok, Dataset.t()} | {:error, Ecto.Changeset.t()}
  def create(attrs) do
    %Dataset{}
    |> Dataset.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Creates a dataset from a staged upload, promoting the raw CSV into durable
  blob storage (CSV-4).

  `attrs` carry the parsed metadata and the `source` embed, with
  `original_blob_ref` pointing at the CSV-1 staging blob (e.g.
  `"uploads/<token>/original.csv"`). This reads those staged bytes, writes them
  under the predictable, id-based key `"datasets/<id>/original.csv"`, and
  re-points the row's `original_blob_ref` at that final key.

  The whole promotion runs in a single transaction: if the staged blob is
  missing or the blob write fails, the insert is rolled back so a dataset is
  never persisted pointing at a missing blob.
  """
  @spec create_from_upload(map()) ::
          {:ok, Dataset.t()} | {:error, Ecto.Changeset.t() | :not_found | term()}
  def create_from_upload(attrs) do
    Repo.transaction(fn ->
      with {:ok, dataset} <- create(attrs),
           {:ok, contents} <- BlobStorage.get(dataset.original_blob_ref),
           ref = original_blob_ref(dataset.id),
           {:ok, ^ref} <- BlobStorage.put(ref, contents),
           {:ok, dataset} <- put_original_blob_ref(dataset, ref) do
        dataset
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # The durable, predictable key for a dataset's raw CSV, derived from its id so
  # the blob can be located without reading the row back.
  defp original_blob_ref(id), do: "datasets/#{id}/original.csv"

  defp put_original_blob_ref(dataset, ref) do
    dataset
    |> Ecto.Changeset.change(original_blob_ref: ref)
    |> Repo.update()
  end
end
