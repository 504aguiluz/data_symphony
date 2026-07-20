defmodule DataSymphony.DatasetsTest do
  @moduledoc """
  Guards DS-3 (#16): `Datasets` context acceptance criteria.

  1. `Datasets.create/1`, `get/1`, `list_recent/1` implemented.
  2. Tests cover polymorphic embed round-tripping.
  3. Context is the only boundary callers use for dataset persistence.
  """

  use DataSymphony.DataCase, async: true

  alias DataSymphony.Datasets
  alias DataSymphony.Datasets.{CSVSource, Dataset}

  @valid_attrs %{
    column_headers: ["date", "revenue"],
    row_count: 100,
    column_count: 2,
    byte_size: 2048,
    original_blob_ref: "datasets/1/original.csv",
    source: %{
      "__type__" => "csv",
      "original_filename" => "sales.csv",
      "uploaded_at" => ~U[2026-06-30 12:00:00Z]
    }
  }

  describe "criterion 1: create/1, get/1, list_recent/1 implemented" do
    test "create/1 persists a dataset and returns {:ok, dataset}" do
      assert {:ok, %Dataset{id: id} = dataset} = Datasets.create(@valid_attrs)
      assert is_integer(id)
      assert dataset.source_type == :csv
    end

    test "create/1 returns {:error, changeset} on invalid attrs, persisting nothing" do
      assert {:error, %Ecto.Changeset{} = changeset} = Datasets.create(%{})
      refute changeset.valid?
      assert Datasets.list_recent() == []
    end

    test "get/1 returns the dataset by id and nil when absent" do
      {:ok, dataset} = Datasets.create(@valid_attrs)

      assert %Dataset{} = fetched = Datasets.get(dataset.id)
      assert fetched.id == dataset.id
      assert Datasets.get(dataset.id + 1) == nil
    end

    test "fetch/1 returns an ok/error tuple for with-chains" do
      {:ok, dataset} = Datasets.create(@valid_attrs)

      assert {:ok, %Dataset{}} = Datasets.fetch(dataset.id)
      assert {:error, :not_found} = Datasets.fetch(dataset.id + 1)
    end

    test "list_recent/1 returns newest first and honors an explicit limit" do
      {:ok, first} = Datasets.create(@valid_attrs)
      {:ok, second} = Datasets.create(@valid_attrs)
      {:ok, third} = Datasets.create(@valid_attrs)

      recent_ids = Enum.map(Datasets.list_recent(), & &1.id)
      assert recent_ids == [third.id, second.id, first.id]

      assert [%Dataset{} = newest] = Datasets.list_recent(limit: 1)
      assert newest.id == third.id
    end

    test "list_recent/1 caps results at the default limit" do
      for _ <- 1..21, do: {:ok, _} = Datasets.create(@valid_attrs)

      assert length(Datasets.list_recent()) == 20
    end
  end

  describe "criterion 2: polymorphic embed round-trips through the context" do
    test "create/1 then get/1 loads the source back as its variant struct" do
      {:ok, created} = Datasets.create(@valid_attrs)

      reloaded = Datasets.get(created.id)

      assert reloaded.source_type == :csv

      assert %CSVSource{
               original_filename: "sales.csv",
               uploaded_at: ~U[2026-06-30 12:00:00Z]
             } = reloaded.source
    end
  end

  describe "criterion 3: the context is the persistence boundary" do
    test "the context exposes the dataset persistence functions" do
      for {fun, arity} <- [create: 1, get: 1, get!: 1, fetch: 1, list_recent: 0, list_recent: 1] do
        assert function_exported?(Datasets, fun, arity),
               "expected Datasets.#{fun}/#{arity} to be the persistence entry point"
      end
    end

    test "the Dataset schema never reaches for the Repo itself" do
      source = File.read!("lib/data_symphony/datasets/dataset.ex")
      refute source =~ "Repo", "persistence belongs in the context, not the schema"
    end
  end
end
