defmodule ReleaseActionMixFixture.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :release_action_mix_fixture,
      version: @version,
      elixir: "~> 1.15",
      description: "Fixture of the release-action tests, never published",
      package: [
        licenses: ["Apache-2.0"],
        links: %{"GitHub" => "https://github.com/hexpm/release-action"}
      ],
      aliases: [docs: &docs/1]
    ]
  end

  defp docs(_args) do
    File.mkdir_p!("doc")
    File.write!("doc/index.html", "<html></html>\n")
  end
end
