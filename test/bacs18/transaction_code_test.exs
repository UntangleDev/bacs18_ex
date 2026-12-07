defmodule Bacs18.TransactionCodeTest do
  use ExUnit.Case, async: true

  alias Bacs18.{Error, TransactionCode}

  test "recognises all official credit, debit, and AUDDIS codes" do
    assert length(TransactionCode.all()) == 10

    for code <- ["99", "Z4", "Z5"] do
      assert TransactionCode.valid?(code)
      assert TransactionCode.credit?(code)
      refute TransactionCode.debit?(code)
      refute TransactionCode.auddis?(code)
      assert {:ok, :credit} == TransactionCode.direction(code)
    end

    for code <- ["01", "17", "18", "19"] do
      assert TransactionCode.valid?(code)
      assert TransactionCode.debit?(code)
      refute TransactionCode.credit?(code)
      refute TransactionCode.auddis?(code)
      assert {:ok, :debit} == TransactionCode.direction(code)
    end

    for code <- ["0N", "0C", "0S"] do
      assert TransactionCode.valid?(code)
      assert TransactionCode.auddis?(code)
      refute TransactionCode.credit?(code)
      refute TransactionCode.debit?(code)
      assert {:ok, :auddis} == TransactionCode.direction(code)
    end
  end

  test "normalises symbolic atoms and rejects unknown codes" do
    assert {:ok, "Z5"} == TransactionCode.normalise(:dividend)
    assert {:ok, "Z4"} == TransactionCode.normalise(:interest)
    assert {:ok, "99"} == TransactionCode.normalise(:direct_credit)
    assert {:ok, "17"} == TransactionCode.normalise(:direct_debit)
    assert {:ok, "0N"} == TransactionCode.normalise(:auddis_new)
    assert {:error, %Error{reason: :invalid_transaction_code}} = TransactionCode.normalise("XX")

    assert {:error, %Error{reason: :invalid_transaction_code}} =
             TransactionCode.normalise(:unknown)

    assert {:error, %Error{reason: :invalid_transaction_code}} = TransactionCode.info(99)
    refute TransactionCode.valid?("z5")
    refute TransactionCode.valid?(99)
  end

  test "maps contra codes correctly" do
    assert TransactionCode.contra_code_for(:credit) == "17"
    assert TransactionCode.contra_code_for(:debit) == "99"
  end
end
