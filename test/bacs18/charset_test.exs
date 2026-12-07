defmodule Bacs18.CharsetTest do
  use ExUnit.Case, async: true

  alias Bacs18.Charset

  describe "valid?/1" do
    test "accepts uppercase letters, digits, space, &, -, /, ." do
      assert Charset.valid?("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 &-/.")
      assert Charset.valid?("")
    end

    test "rejects lowercase, disallowed punctuation, control chars, and non-ASCII" do
      refute Charset.valid?("abc")
      refute Charset.valid?("A'B")
      refute Charset.valid?("A,B")
      refute Charset.valid?("A@B")
      refute Charset.valid?("A\tB")
      refute Charset.valid?("A\nB")
      refute Charset.valid?("CAFÉ")
      refute Charset.valid?(123)
    end
  end

  describe "digits?/1 and parse_uint/1" do
    test "accepts pure ASCII digits" do
      assert Charset.digits?("0")
      assert Charset.digits?("0123456789")
      assert Charset.parse_uint("00000000000") == {:ok, 0}
      assert Charset.parse_uint("99999999999") == {:ok, 99_999_999_999}
    end

    test "rejects empty, signs, spaces, and non-digits" do
      refute Charset.digits?("")
      refute Charset.digits?("+123")
      refute Charset.digits?("-123")
      refute Charset.digits?(" 123")
      refute Charset.digits?("123 ")
      refute Charset.digits?(123)

      assert Charset.parse_uint("") == :error
      assert Charset.parse_uint("+0001") == :error
      assert Charset.parse_uint("-0001") == :error
      assert Charset.parse_uint(" 0001") == :error
      assert Charset.parse_uint("12A4") == :error
      assert Charset.parse_uint(nil) == :error
    end
  end

  describe "format_uint/2" do
    test "zero-pads to exact width" do
      assert Charset.format_uint(0, 6) == {:ok, "000000"}
      assert Charset.format_uint(42, 6) == {:ok, "000042"}
      assert Charset.format_uint(999_999, 6) == {:ok, "999999"}
    end

    test "returns errors on negative, overflow, or invalid type" do
      assert Charset.format_uint(-1, 6) == {:error, :negative}
      assert Charset.format_uint(1_000_000, 6) == {:error, :overflow}
      assert Charset.format_uint("42", 6) == {:error, :invalid_type}
    end
  end

  describe "format_text/2 and trim_trailing_spaces/1" do
    test "right-pads with ASCII spaces and rejects invalid inputs" do
      assert Charset.format_text("ABC", 6) == {:ok, "ABC   "}
      assert Charset.format_text("ABCDEF", 6) == {:ok, "ABCDEF"}
      assert Charset.format_text("ABCDEFG", 6) == {:error, :too_long}
      assert Charset.format_text("abc", 6) == {:error, :invalid_charset}
      assert Charset.format_text(:abc, 6) == {:error, :invalid_type}
    end

    test "trims only trailing ASCII spaces" do
      assert Charset.trim_trailing_spaces("  ABC   ") == "  ABC"
      assert Charset.trim_trailing_spaces("     ") == ""
      assert Charset.trim_trailing_spaces("") == ""
      assert Charset.trim_trailing_spaces("ABC") == "ABC"
    end
  end

  describe "alphanumeric?/1, all_spaces?/1, all_zeros?/1" do
    test "checks character classes accurately" do
      assert Charset.alphanumeric?("AB12")
      refute Charset.alphanumeric?("AB 12")
      refute Charset.alphanumeric?("ab12")

      assert Charset.all_spaces?("    ")
      refute Charset.all_spaces?("  A ")

      assert Charset.all_zeros?("000000")
      refute Charset.all_zeros?("000100")
    end
  end

  describe "sanitise/2" do
    test "transliterates Unicode, drops apostrophes, normalises dashes, and truncates" do
      assert Charset.sanitise("  josé   o’connor  ") == "JOSE OCONNOR"
      assert Charset.sanitise("Müller–Straße & Co.") == "MULLER-STRASSE & CO."
      assert Charset.sanitise("Søren Ægir Łódź") == "SOREN AEGIR LODZ"
      assert Charset.sanitise("Hello, (World)! #1") == "HELLO WORLD 1"
      assert Charset.sanitise("AB CD EF GH", max_length: 6) == "AB CD"
      assert Charset.sanitise(<<0xFF, "abc", 0xFE>>) == "ABC"
    end
  end
end
