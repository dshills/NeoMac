import Testing

@Test func vendoredNvimIsThePinnedVersion() throws {
  let pinnedVersion = try VendoredNvim.pinnedVersion()
  #expect(pinnedVersion.hasPrefix("v"))
  let output = try VendoredNvim.run(["--version"])
  let firstLine = output.split(separator: "\n").first.map(String.init) ?? ""
  #expect(firstLine == "NVIM \(pinnedVersion)")
}

@Test func vendoredNvimMeetsTheMinimumApiLevel() throws {
  // PLAT-4: api_level 14 or higher. Read it from Neovim itself.
  let output = try VendoredNvim.run([
    "--headless", "--clean", "-c", "lua io.stdout:write(vim.version().api_level)", "-c", "qa!",
  ])
  let level = try #require(Int(output.trimmingCharacters(in: .whitespacesAndNewlines)))
  #expect(level >= 14)
}
