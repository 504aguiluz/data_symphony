defmodule DataSymphony.DatasetsBlobStorageTest do
  @moduledoc """
  Guards CSV-4: Raw CSV blob storage acceptance criteria.

  1. Uploaded CSV written via the blob adapter.
  2. Blob reference persisted on the dataset row.
  3. Failure path leaves no dangling dataset/blob mismatch.
  """

  use DataSymphony.DataCase, async: false

  alias DataSymphony.BlobStorage
  alias DataSymphony.BlobStorage.Filesystem
  alias DataSymphony.Datasets
  alias DataSymphony.Datasets.Dataset

  @contents "name,score\nada,42\n"
  @staged_ref "uploads/tok3n/scores.csv"

  @base_attrs %{
    column_headers: ["name", "score"],
    row_count: 1,
    column_count: 2,
    byte_size: 18,
    original_blob_ref: @staged_ref,
    source: %{
      "__type__" => "csv",
      "original_filename" => "scores.csv",
      "uploaded_at" => ~U[2026-06-30 12:00:00Z]
    }
  }

  # A blob adapter whose writes always fail, letting us exercise the CSV-4
  # rollback path. Reads return the staged bytes so promotion reaches the write.
  defmodule FailingPut do
    @behaviour DataSymphony.BlobStorage

    @impl true
    def put(_ref, _contents), do: {:error, :blob_unavailable}

    @impl true
    def get(_ref), do: {:ok, "name,score\nada,42\n"}

    @impl true
    def stream(_ref), do: {:ok, ["name,score\n", "ada,42\n"]}

    @impl true
    def url(_ref), do: {:error, :not_supported}
  end

  setup do
    # Isolate each test behind a unique filesystem root and restore the adapter
    # config we mutate so tests stay independent.
    root = Path.join(System.tmp_dir!(), "ds_csv4_test_#{System.unique_integer([:positive])}")
    saved_root = Application.get_env(:data_symphony, Filesystem)
    saved_adapter = Application.get_env(:data_symphony, BlobStorage)

    Application.put_env(:data_symphony, Filesystem, root: root)

    on_exit(fn ->
      File.rm_rf!(root)
      restore(Filesystem, saved_root)
      restore(BlobStorage, saved_adapter)
    end)

    :ok
  end

  defp restore(module, nil), do: Application.delete_env(:data_symphony, module)
  defp restore(module, value), do: Application.put_env(:data_symphony, module, value)

  describe "criterion 1: uploaded CSV written via the blob adapter" do
    test "promotes the staged bytes to the id-based final key" do
      {:ok, @staged_ref} = BlobStorage.put(@staged_ref, @contents)

      assert {:ok, %Dataset{} = dataset} = Datasets.create_from_upload(@base_attrs)

      final_ref = "datasets/#{dataset.id}/original.csv"
      assert {:ok, @contents} = BlobStorage.get(final_ref)
    end

    test "reconciles the CSV-1 staging key with the final dataset key" do
      {:ok, @staged_ref} = BlobStorage.put(@staged_ref, @contents)

      assert {:ok, dataset} = Datasets.create_from_upload(@base_attrs)

      assert String.starts_with?(@staged_ref, "uploads/")
      assert dataset.original_blob_ref == "datasets/#{dataset.id}/original.csv"
    end
  end

  describe "criterion 2: blob reference persisted on the dataset row" do
    test "the final key is stored on the persisted row, not just the struct" do
      {:ok, @staged_ref} = BlobStorage.put(@staged_ref, @contents)

      assert {:ok, dataset} = Datasets.create_from_upload(@base_attrs)

      reloaded = Datasets.get(dataset.id)
      assert reloaded.original_blob_ref == "datasets/#{dataset.id}/original.csv"
    end
  end

  describe "criterion 3: failure path leaves no dangling dataset/blob mismatch" do
    test "creates no dataset when the staged blob is missing" do
      attrs = %{@base_attrs | original_blob_ref: "uploads/gone/missing.csv"}

      assert {:error, :not_found} = Datasets.create_from_upload(attrs)
      assert Datasets.list_recent() == []
    end

    test "rolls back the dataset when the blob write fails" do
      Application.put_env(:data_symphony, BlobStorage, adapter: FailingPut)

      assert {:error, :blob_unavailable} = Datasets.create_from_upload(@base_attrs)

      # Restore a working adapter before asserting so the read is not affected.
      Application.delete_env(:data_symphony, BlobStorage)
      assert Datasets.list_recent() == []
    end

    test "creates no dataset when the attributes are invalid" do
      assert {:error, %Ecto.Changeset{}} = Datasets.create_from_upload(%{})
      assert Datasets.list_recent() == []
    end
  end
end
