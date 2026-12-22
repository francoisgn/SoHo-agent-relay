# Diagram sources

`overview*.svg`, `functional*.svg` (the path of one action) and
`architecture*.svg` (what the relay is made of), light and dark, in this folder
are generated from code, Excalidraw style (Excalifont, sketchy strokes), with
their sources next to them (house style D3):

- `gen.py OUTDIR`: layout as code, writes `overview.excalidraw`,
  `functional.excalidraw`, `architecture.excalidraw` and their `-dark` variants.
  Seeds are fixed: a second run gives the same files. All six `.excalidraw`
  files are kept here: they open at excalidraw.com for a quick look or edit
  (but the next `gen.py` run overwrites hand edits: change `gen.py` instead).
- `render.py OUTDIR NAME...`: exports each `.excalidraw` to `.svg` and a 2x
  `.png` preview through headless Chrome (`$CHROME`, default: the macOS
  location; `--no-sandbox` added when run as root in a container). Each SVG
  carries the `<!-- svg-source:excalidraw -->` marker. The SVG is self-contained: Excalidraw subsets Excalifont to the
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
python3 docs/diagrams/gen.py docs/diagrams
EXCALIDRAW_TOOLS=$HOME/.cache/relay-diagram-tools python3 docs/diagrams/render.py docs/diagrams \
  overview overview-dark functional functional-dark architecture architecture-dark
rm docs/diagrams/*.png   # previews: look at them, do not commit them
```

Update a diagram in the same commit as the change it describes: `overview`
follows `docker-compose.yml` and the integrations, `functional` follows
`policy/managed-settings.json` and its hooks, `architecture` follows the layout
of `claude-relay/` and the scripts. No personal data in a label: generic terms
only ("NAS", "phone", "docker-host", "operator's Mac").
