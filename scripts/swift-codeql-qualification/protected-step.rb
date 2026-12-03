# Read only the trusted workflow from the same checked-out default-branch commit.
# The qualification uses the exact protected build settings and compile commands.
require "yaml"
step_names = {
  "preflight" => "Validate Release Swift settings before tracing",
  "compile" => "Compile Release Swift sources for CodeQL"
}
job = YAML.safe_load(File.read(".github/workflows/ci.yml"), aliases: true).fetch("jobs").fetch("ios-swift-codeql")
name = step_names.fetch(ARGV.fetch(0))
matches = job.fetch("steps").select { |step| step["name"] == name }
abort "Expected one protected bash step named #{name}" unless matches.length == 1 && matches[0]["shell"] == "bash"
puts matches[0].fetch("run")
