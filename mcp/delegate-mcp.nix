{ writers, python3Packages }:

# Lets an orchestrating coding agent hand bulk reading to cheaper models behind an OpenAI-compatible gateway. It reads
# files on the machine it runs on, so it is for the agent's own computer, not for a server. httpx comes with mcp.
writers.writePython3Bin "delegate-mcp" {
  libraries = [ python3Packages.mcp python3Packages.httpx ];
  flakeIgnore = [ "E501" ];
} (builtins.readFile ./delegate-mcp.py)
