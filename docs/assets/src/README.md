# Visual sources

The diagrams and their sources live in [`docs/diagrams/`](../../diagrams/README.md).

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
