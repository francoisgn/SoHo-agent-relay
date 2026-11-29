# Diagram sources

`architecture*.svg`, `flow*.svg` and `composition*.svg` (light and dark) in
`docs/assets/` are generated from code, Excalidraw style (Excalifont, sketchy
strokes):

- `gen.py OUTDIR`: layout as code, writes `architecture.excalidraw`,
  `flow.excalidraw`, `composition.excalidraw` and their `-dark` variants. Seeds
  are fixed: a second run gives the same files. The three light `.excalidraw`
  files are kept here: they open at excalidraw.com for a quick look or edit
  (but the next `gen.py` run overwrites hand edits: change `gen.py` instead).
- `render.py OUTDIR NAME...`: exports each `.excalidraw` to `.svg` and a 2x
  `.png` preview through headless Chrome (`$CHROME`, default: the macOS
  location). The SVG is self-contained: Excalidraw subsets Excalifont to the
  glyphs used and embeds it as a `data:` URI, and `render.py` fails if the
  font is missing or if anything points to an external URL (GitHub shows the
  file through `<img>`, which loads nothing from outside). The PNG is a
  screenshot of that SVG inside an `<img>`: look at it before committing.

`render.py` needs a tools folder that is not committed (`$EXCALIDRAW_TOOLS`):
`excalidraw.bundle.js`, the `exportToSvg` function of Excalidraw 0.18 bundled
for the browser, and `fonts/Excalifont/*.woff2`. Build it once, outside the
repository (Node.js and npm required):

```sh
tools=$HOME/.cache/relay-diagram-tools && mkdir -p "$tools" && cd "$tools"
npm init -y >/dev/null
npm install --no-fund --no-audit --save-exact \
  @excalidraw/excalidraw@0.18.0 react@18.3.1 react-dom@18.3.1 esbuild@0.25.12
printf '%s\n' 'export { exportToSvg } from "@excalidraw/excalidraw";' >entry.js
npx esbuild entry.js --bundle --minify --format=iife --global-name=ExcalidrawLib \
  --define:process.env.NODE_ENV='"production"' --define:import.meta.env='{}' \
  --define:import.meta.url='"http://localhost/"' --loader:.css=empty \
  --outfile=excalidraw.bundle.js
mkdir -p fonts && cp -R node_modules/@excalidraw/excalidraw/dist/prod/fonts/Excalifont fonts/
```

Then, from the root of the repository:

```sh
out=$(mktemp -d)
python3 docs/assets/src/gen.py "$out"
EXCALIDRAW_TOOLS=$HOME/.cache/relay-diagram-tools python3 docs/assets/src/render.py "$out" \
  architecture architecture-dark flow flow-dark composition composition-dark
cp "$out"/*.svg docs/assets/
cp "$out"/architecture.excalidraw "$out"/flow.excalidraw "$out"/composition.excalidraw docs/assets/src/
```

Update a diagram in the same commit as the change it describes: `architecture`
follows `docker-compose.yml` and the integrations, `flow` follows
`policy/managed-settings.json` and its hooks, `composition` follows the layout
of `claude-relay/` and the scripts. No personal data in a label: generic terms
only ("NAS", "phone", "docker-host", "operator's Mac").

## Header and social preview

`../header.svg` is the source of `../header.png` (README banner, 2560×720, 2x)
and `../social-preview.html` the source of `../social-preview.png` (1280×640,
uploaded by hand in the repository Settings → Social preview). Both sources
are self-contained (JetBrains Mono embedded as a `data:` URI, SIL OFL 1.1):
no network at render time. One command renders both through headless Chrome:

```sh
docs/assets/src/render-visuals.sh        # CHROME=/path/to/chrome to override
```

The mascot is the same drawing in both files: change it in both.
