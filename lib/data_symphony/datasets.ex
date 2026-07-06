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

  alias DataSymphony.Datasets.Dataset
  alias DataSymphony.Repo

  # Default number of datasets returned by `list_recent/1` when the caller does
  # not specify a limit. Callers can override or lift the cap via `:limit`.
  @default_recent_limit 20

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
end
