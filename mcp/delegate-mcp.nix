{ writers, python3Packages }:

# Lets an orchestrating coding agent hand bulk reading to cheaper models behind an OpenAI-compatible gateway. It reads
# files on the machine it runs on, so it is for the agent's own computer, not for a server. httpx comes with mcp.
# regex gives grep a time limit, so a slow pattern from a model cannot hang a thread.
writers.writePython3Bin "delegate-mcp" {
  libraries = [ python3Packages.mcp python3Packages.httpx python3Packages.regex ];
  flakeIgnore = [ "E501" ];
} (builtins.readFile ./delegate-mcp.py)
