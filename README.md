# Bacs18

[![Hex.pm](https://img.shields.io/hexpm/v/bacs18.svg)](https://hex.pm/packages/bacs18)
[![Hex Docs](https://img.shields.io/badge/hex-docs-lightgreen.svg)](https://hexdocs.pm/bacs18/)
[![Total Downloads](https://img.shields.io/hexpm/dt/bacs18.svg)](https://hex.pm/packages/bacs18)
[![License](https://img.shields.io/hexpm/l/bacs18.svg)](https://github.com/UntangleDev/bacs18_ex/blob/main/LICENSE)

UK **Bacs Standard 18 (STD18)** fixed-width binary parser, validator, and generator
in Elixir — tailored for **VCT dividend payouts (`Z5`)**, **interest runs (`Z4`)**,
and **share redemptions / buybacks (`99`)**, with pre-flight UK sort code / account
number modulus checking powered by [`Modcheck`](https://github.com/UntangleDev/modcheck)
(Vocalink / Pay.UK v9.20).

## Features

- **Binary pattern matching throughout**: decodes 80-byte ISO 1001 header/trailer
  labels (`VOL1`, `HDR1`, `HDR2`, `UHL1`, `EOF1`, `EOF2`, `UTL1`) and 100-byte /
  106-byte data records with exact bitstring widths — zero off-by-one slicing bugs.
- **All three wire formats**: auto-detects and generates contiguous fixed-width
  streams (`:none`), CRLF (`:crlf`), and LF (`:lf`), including multi-file volumes
  (`VOL1` + multiple `HDR1..UTL1` files).
- **Constant-memory streaming**: `Bacs18.stream_file/2` reads large payout files
  in fixed 64 KiB binary chunks using raw `:file` handles.
- **Strict accounting reconciliation**: validates `VOL1` ↔ `HDR1` ↔ `EOF1` and
  `HDR2` ↔ `EOF2` mirroring, block counts, `UTL1` debit/credit monetary totals,
  item counts, AUDDIS DDI counts, and optional double-entry balancing.
- **Automatic `CONTRA` balancing**: supports `contra: :auto` (grouped by
  originating account, processing date, and direction, splitting contras above
  the 11-digit £999,999,999.99 single-record cap), `contra: :none` (for bank
  portals that auto-generate contras), and `contra: :preserve` (lossless round-trips).
- **Vocalink modulus checking via `Modcheck`**: validates originating and investor
  bank details against `VALACDOS.txt` and `SCSUBTAB.txt` cached in lock-free
  `:persistent_term`, with automatic Vocalink Section 2.1.2 normalisation for
  6-, 7-, 9-, and 10-digit nonstandard UK accounts and full batch error reporting.
- **Safe fixed-width encoding**: unsigned ASCII byte digit validation (rejects
  `+`/`-` signs), explicit overflow errors (never silently truncates), optional
  UTF-8 → Bacs charset sanitisation (`Bacs18.Charset.sanitise/2`), and bounded
  error value previews.

## Installation

Add `bacs18` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:bacs18, "~> 0.1.0"}
  ]
end
```

## Usage

### Generate a VCT Dividend Payout File (`Z5`)

```elixir
{:ok, binary, report} =
  Bacs18.dividend_run(
    [
      sun: "123456",
      serial_number: "260042",
      originating_sort_code: "08-99-99",
      originating_account_number: "66374958",
      originator_name: "NORTHERN VCT PLC",
      processing_date: ~D[2026-12-10],
      creation_date: ~D[2026-12-07],
      payouts: [
        %{
          sort_code: "10-79-99",
          account_number: "88837491",
          name: "Renée O'Connor",
          amount: 125_050,
          reference: "DIV2026-0001"
        },
        %{
          sort_code: "18-00-02",
          account_number: "00000190",
          name: "Alan Turing",
          amount: 75_000,
          reference: "DIV2026-0002"
        }
      ]
    ],
    sanitise: true
  )

report.total_gbp    #=> "£2,000.50"
report.payout_count #=> 2
report.contra_count #=> 1
report.balanced?    #=> true
```

Use `Bacs18.interest_run/2` for `Z4` interest payments and `Bacs18.redemption_run/2`
for `99` share redemptions/buybacks.

### Parse, Reconcile, and Modulus-Check an Existing File

```elixir
{:ok, submission} = Bacs18.parse_file("payout.std18", require_balanced: true)
Bacs18.Submission.summary(submission)

# Batch Vocalink modulus check across all investor accounts
{:ok, bank_report} = Bacs18.validate_bank_details(submission)
```

### Stream Large Files in Constant Memory

```elixir
"large_dividend_run.std18"
|> Bacs18.stream_file()
|> Stream.filter(&match?({:record, _, _}, &1))
|> Enum.reduce(0, fn {:record, rec, _idx}, acc ->
  if Bacs18.Record.contra?(rec), do: acc, else: acc + rec.amount
end)
```

## Supported Transaction Codes

| Code | Atom | Direction | Description |
| :--- | :--- | :--- | :--- |
| `99` | `:direct_credit` | `:credit` | Bacs Direct Credit / Credit Contra |
| `Z4` | `:interest` | `:credit` | Interest Payment |
| `Z5` | `:dividend` | `:credit` | Dividend Payment |
| `01` | `:direct_debit_first` | `:debit` | Direct Debit (First Collection) |
| `17` | `:direct_debit` | `:debit` | Direct Debit (Regular) / Debit Contra |
| `18` | `:direct_debit_representation` | `:debit` | Direct Debit (Re-presentation) |
| `19` | `:direct_debit_final` | `:debit` | Direct Debit (Final Collection) |
| `0N` | `:auddis_new` | `:auddis` | AUDDIS New Instruction |
| `0C` | `:auddis_cancel` | `:auddis` | AUDDIS Cancellation Instruction |
| `0S` | `:auddis_convert` | `:auddis` | AUDDIS Conversion Instruction |

## Benchmarks

Run the [Benchee](https://hexdocs.pm/benchee) microbenchmarks (single-call latency & memory allocation) and 10,000-record throughput benchmarks:

```bash
mix run bench/codec_bench.exs
mix run bench/throughput_bench.exs
```

## License

MIT License — see [LICENSE](LICENSE).
