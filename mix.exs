defmodule Bacs18.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/UntangleDev/bacs18"

  def project do
    [
      app: :bacs18,
      version: @version,
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: description(),
      package: package(),
      docs: docs(),
      dialyzer: dialyzer(),
      test_coverage: [
        summary: [threshold: 90]
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      # Uses local sibling path because UntangleDev/modcheck is a SHA-256 Git repo
      # and Mix.SCM.Git initializes a SHA-1 client before fetching.
      {:modcheck, path: "../modcheck"},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:stream_data, "~> 1.1", only: [:dev, :test]}
    ]
  end

  defp description do
    """
    UK Bacs Standard 18 (STD18) fixed-width binary parser, validator, and generator
    in Elixir, with VCT dividend/redemption payout workflows and Vocalink modulus
    checking powered by Modcheck.
    """
  end

  defp package do
    [
      name: "bacs18",
      licenses: ["MIT"],
      files: ~w(lib .formatter.exs mix.exs README.md LICENSE),
      links: %{
        "GitHub" => @source_url
      }
    ]
  end

  defp docs do
    [
      main: "Bacs18",
      source_ref: "v#{@version}",
      source_url: @source_url,
      extras: ["README.md", "LICENSE"],
      groups_for_modules: [
        "Core API": [
          Bacs18,
          Bacs18.Submission,
          Bacs18.File,
          Bacs18.Record,
          Bacs18.Error
        ],
        "Parsing & Generation": [
          Bacs18.Parser,
          Bacs18.Generator,
          Bacs18.Validator
        ],
        "Labels (80-Byte)": [
          Bacs18.Labels.VOL1,
          Bacs18.Labels.HDR1,
          Bacs18.Labels.HDR2,
          Bacs18.Labels.UHL1,
          Bacs18.Labels.UTL1
        ],
        "VCT Payouts & Validation": [
          Bacs18.Dividend,
          Bacs18.BankValidator
        ],
        Primitives: [
          Bacs18.Charset,
          Bacs18.JulianDate,
          Bacs18.TransactionCode
        ]
      ]
    ]
  end

  defp dialyzer do
    [
      plt_file: {:no_warn, "priv/plts/project.plt"}
    ]
  end
end
