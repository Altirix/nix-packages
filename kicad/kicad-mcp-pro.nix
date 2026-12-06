{ lib, python313, fetchPypi, fetchFromGitLab, kicad }:

# KiCad MCP Pro: schematic and board reading and editing, KiCad's own ERC/DRC, DFM, BOM and manufacturing exports
# (kicad-cli, on the server's PATH). Newer than nixpkgs on several fronts, so it gets a Python package set of its
# own: the MCP SDK 2.x (with mcp-types, httpx2 and httpcore2 to match), kicad-python from git (built against `kicad`,
# the KiCad it talks to) and kicad-sch-api. Nothing outside this server sees them. Tests are off for the
# overridden ones, upstream runs them; check `kicad-mcp-pro --help` after a bump.
let
  pypi = pname: version: hash: fetchPypi { inherit pname version hash; };

  python = python313.override {
    self = python;
    packageOverrides = pyself: pysuper: {
      httpcore2 = pysuper.httpcore2.overridePythonAttrs (_: {
        version = "2.16.0";
        src = pypi "httpcore2" "2.16.0" "sha256-xyzQQTVjsX4c2DVGd9/4h0ZvjsJVFnl1npMSZTRChkM=";
        # Only reads its version, which the build sets.
        postPatch = ''
          substituteInPlace pyproject.toml --replace-fail '"uv-dynamic-versioning>=0.14.1"' '"uv-dynamic-versioning"'
        '';
        preCheck = "";
        doCheck = false;
      });

      httpx2 = pysuper.httpx2.overridePythonAttrs (old: {
        version = "2.16.0";
        src = pypi "httpx2" "2.16.0" "sha256-DVTJgSjo8v9/u94Pyow1nl8DLt6qqsRDzbfzH2hbzX8=";
        postPatch = ''
          substituteInPlace pyproject.toml --replace-fail '"uv-dynamic-versioning>=0.14.1"' '"uv-dynamic-versioning"'
        '';
        preCheck = "";
        dependencies = old.dependencies ++ [ pyself.truststore ];
        pythonRelaxDeps = [ "idna" ];
        doCheck = false;
      });

      mcp-types = pyself.buildPythonPackage {
        pname = "mcp-types";
        version = "2.3.0";
        pyproject = true;
        src = pypi "mcp_types" "2.3.0" "sha256-0eRlSe2zXuGalJQPzubRrd1+WJq36pLdqD9dhHgfw2I=";
        build-system = [ pyself.hatchling pyself.uv-dynamic-versioning ];
        dependencies = [ pyself.pydantic pyself.typing-extensions ];
        pythonImportsCheck = [ "mcp_types" ];
      };

      mcp = pysuper.mcp.overridePythonAttrs (_: {
        version = "2.3.0";
        src = pypi "mcp" "2.3.0" "sha256-ixR6UEQc8FnciMaE4K7tNofwqg85xs3nuQMw7/0rNNg=";
        postPatch = "";
        dependencies = with pyself; [
          anyio
          httpx2
          jsonschema
          mcp-types
          opentelemetry-api
          pydantic
          pyjwt
          python-multipart
          sse-starlette
          starlette
          typing-extensions
          typing-inspection
          uvicorn
        ] ++ pyself.pyjwt.optional-dependencies.crypto;
        doCheck = false;
      });

      # Its main branch, for the headless API (open_document, create_document) that KiCad's development branch
      # serves: its bindings are generated from `kicad`'s own API definitions, the revision it pins
      # (kicad-master.nix), in place of its git submodule. Bump both together.
      kicad-python = pysuper.kicad-python.overridePythonAttrs (old: {
        # The version of its pyproject.toml and the commit's date: nixpkgs checks a version against the wheel's
        # unless it has `unstable-`.
        version = "0.10.0.dev0-unstable-2026-11-27";
        src = fetchFromGitLab {
          owner = "kicad/code";
          repo = "kicad-python";
          rev = "224f78a1db4e5ba2dfbd3b1ff52b4e2cad145733";
          hash = "sha256-x9YGilvGR08Jf9XOPkXRT9h60uUwz8OAW72QYmUkGH4=";
        };
        postUnpack = ''
          mkdir -p $sourceRoot/kicad/api
          cp -r ${kicad.base.src}/api/proto $sourceRoot/kicad/api/proto
          chmod -R u+w $sourceRoot/kicad
        '';
        # protoc comes from nixpkgs' protobuf (nativeBuildInputs), not a wheel.
        postPatch = old.postPatch + ''
          substituteInPlace pyproject.toml --replace-fail '"protoc-wheel-0==29"' ""
        '';
        pythonRelaxDeps = [ "protobuf" "pynng" "jsonschema" "zstandard" ];
        dependencies = old.dependencies ++ [ pyself.jsonschema pyself.zstandard ];
        doCheck = false;
      });

      kicad-sch-api = pyself.buildPythonPackage {
        pname = "kicad-sch-api";
        version = "0.5.6";
        pyproject = true;
        src = pypi "kicad_sch_api" "0.5.6" "sha256-8AH6/98XRdelLpBja+K8SuNGOQlJH/+fnUD+H3hC024=";
        # Its own MCP server (mcp_server/, FastMCP on the 1.x SDK) isn't used, only the library.
        postPatch = ''
          rm -r mcp_server
        '';
        pythonRemoveDeps = [ "mcp" "fastmcp" ];
        build-system = [ pyself.setuptools pyself.wheel ];
        dependencies = with pyself; [ sexpdata pydantic jinja2 ];
        pythonImportsCheck = [ "kicad_sch_api" ];
      };
    };
  };
in
python.pkgs.buildPythonApplication (finalAttrs: {
  pname = "kicad-mcp-pro";
  version = "4.27.1";
  pyproject = true;

  src = pypi "kicad_mcp_pro" finalAttrs.version "sha256-Rj6ZEhrgCAzyv2Hl2bR4DM61pOCwCEeQLtnwrmh4Stg=";

  build-system = [ python.pkgs.hatchling ];

  # Minor versions ahead of nixpkgs, their APIs are what it uses.
  pythonRelaxDeps = [
    # It pins below 0.10, the git build its headless patch needs is 0.10.0.dev0.
    "kicad-python"
    "opentelemetry-exporter-otlp"
    "opentelemetry-sdk"
    "pydantic-settings"
    "pyjwt"
    # It asks for 0.5, nixpkgs has 0.3: svg_to_bytes, all it calls (the PNG renders), takes the same arguments.
    "resvg-py"
    "urllib3"
  ];

  dependencies = with python.pkgs; [
    anyio
    authlib
    cryptography
    defusedxml
    idna
    kicad-python
    kicad-sch-api
    mcp
    opentelemetry-exporter-otlp
    opentelemetry-sdk
    packaging
    pillow
    pydantic
    pydantic-settings
    pyjwt
    python-dotenv
    resvg-py
    rich
    sexpdata
    starlette
    structlog
    typer
    urllib3
    websockets
  ] ++ mcp.optional-dependencies.cli or [ ];

  # Headless KiCad (kicad-cli api-server, nix-config's modules/services/mcp/servers/kicad.nix): its development version
  # counts as the release it leads to, and the board selected with kicad_set_project is opened (or created) there, the
  # one before saved and closed.
  patches = [
    ./kicad-mcp-pro-headless.patch
    # nixpkgs' protobuf (7) is ahead of the one upstream tests with and no longer has FieldDescriptor.label, which
    # turning a footprint asked for (pcb_place_component with rotation_deg).
    ./kicad-mcp-pro-protobuf.patch
    # What agents ran into on real boards: pcb_delete_items couldn't clear every track (all_of), and run_drc
    # returned KiCad's whole report and every finding (a summary unless detail=true).
    ./kicad-mcp-pro-tool-fixes.patch
    # Git with the project's remote, which it had none of: vcs_fetch, vcs_branch, vcs_pull (a merge, undone on a
    # conflict) and vcs_push (never forced). Remote branches are always named, .git/config may be read-only.
    ./kicad-mcp-pro-git-remote.patch
    # KiCadRoutingTools in place of FreeRouting, which stalled for hours on a board with copper on it: its
    # scripts as a background job on a copy of the board (route_krt_start, route_krt_status, route_krt_cancel),
    # route_krt_apply to make a result the board, route_krt_docs for its documentation and routing skills.
    # FreeRouting's DSN, SES and autorouter tools aren't registered.
    ./kicad-mcp-pro-krt.patch
    # The project as a workspace, so agents get at it as they would on a PC: file_list, file_read, file_search,
    # file_write and file_edit in its repo (never its .git), shell_run (with shell_status and shell_cancel for
    # what runs on), kicad_ipc (KiCad's own API requests as JSON, any of them), pcb_render_png (the board, or a
    # step or KRT result, as an image), and a step after every call that changed a file: a commit on
    # refs/kicad-mcp/steps through an index of its own (vcs_list_steps, vcs_diff_steps, vcs_restore_step).
    ./kicad-mcp-pro-workspace.patch
  ];

  pythonImportsCheck = [ "kicad_mcp" ];

  meta = {
    description = "MCP server for KiCad schematic and PCB work";
    homepage = "https://github.com/oaslananka/kicad-mcp-pro";
    license = lib.licenses.mit;
    mainProgram = "kicad-mcp-pro";
  };
})
