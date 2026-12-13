# RecipeBook

Recipes in one standard JSON format, sorted by type, read on the Xteink X4 Pro by the Recipe Book app.

New recipes are added with the `recipe-book` skill: give Claude a link to a recipe and it writes the
file, files it under the right type, rebuilds the index and pushes.

## Layout

```
categories.json                  the recipe types, in the order the app lists them
recipes/<category>/<id>.json     one file per recipe
index.json                       built by tools/recipe.py; the app reads this first
tools/recipe.py                  fix, check and index
app/                             source of the X4 Pro app
```

Types: Breakfast, Mains, Soups and Stews, Salads, Sides, Breads, Desserts, Snacks and Starters,
Drinks, Sauces and Basics. Add or rename one in `categories.json` (an `id` of lower-case words
joined by hyphens, a display `name`, and an optional `short` name for the app's home tiles,
which hold about 12 letters).

## Recipe format

```json
{
  "schema": 1,
  "id": "classic-banana-bread",
  "title": "Classic Banana Bread",
  "category": "breads",
  "source": { "name": "Simply Recipes", "url": "https://www.simplyrecipes.com/..." },
  "author": "Elise Bauer",
  "description": "One or two sentences in our own words.",
  "yield": "1 loaf",
  "servings": 8,
  "time": { "prep": 10, "cook": 60, "total": 70 },
  "tags": ["quick bread", "bananas"],
  "ingredients": [
    { "name": "", "items": ["3 ripe bananas, mashed", "1/3 cup melted butter"] }
  ],
  "steps": [
    { "name": "", "items": ["Heat the oven to 350 F and butter a loaf pan.", "..."] }
  ],
  "notes": ["Keeps 3 days wrapped at room temperature."],
  "added": "2026-12-02"
}
```

- Required: `schema`, `id`, `title`, `category`, `source.url`, `ingredients`, `steps`, `added`.
- `id` is the title as lower-case words joined by hyphens, and the file name.
- `ingredients` and `steps` are lists of groups. A group's `name` is empty for a plain list, or a
  heading such as "For the glaze". Ingredient lines keep the source's amounts exactly.
- `time` is in whole minutes. `servings` is a whole number; `yield` is free text ("1 loaf").
- Text is plain ASCII: 1/2 rather than the fraction sign, 350 F rather than the degree sign.
  `tools/recipe.py fix` converts these.
- This repo is public. Method steps and descriptions are written in our own words, with the
  source linked, rather than copied from the page.

## Tools

```
python3 tools/recipe.py fix recipes/breads/classic-banana-bread.json
python3 tools/recipe.py check          # every recipe
python3 tools/recipe.py index          # rebuild index.json
python3 tools/recipe.py all            # fix, check and index everything
```

## The X4 Pro app

`app/` holds the Recipe Book app in the standard XteinkStuff project layout: `app/src/main.lua`
is the source, with `manifest.json` and `icon.png` beside it. `recipebook.xtapp` in the repo root
is the latest package; install that file as is. To rebuild it, with
[jdfree3/XteinkStuff](https://github.com/jdfree3/XteinkStuff) cloned next to this repo:

```
python3 ../XteinkStuff/tools/build_app.py .   # bundles, checks against Lua 5.5, writes recipebook.xtapp
```

Bump `version` in `app/manifest.json` before building a package to hand over.

The app reads
`index.json`, the recipe files and the pictures in `app/art/` from this repo's `main` branch, saves
them for offline use, and fetches a recipe again when its `rev` in the index changes. The pictures
are black and white JPEGs at the exact size they are drawn (the device does not scale them); after
changing one, bump `ART_V` in `app/src/main.lua` so devices fetch it again. Star ratings are kept on the
device itself, and so are personal notes (up to 12 short lines per recipe, typed with the on-screen
keyboard from the My notes block on a recipe's first page) and each type's own sort order (the Sort
button on its list; the menu's choice is the default). Uninstalling the app deletes them. Up to 3 recipes stay open as tabs along the bottom of the recipe screen, each with its type icon (tap a tab to switch, the X on the
active tab closes it; tabs reset when the app is closed), and Back (with Ingredients and Method beside it on recipes) is at the top left of every
screen. Tap Refresh to pick up new recipes;
GitHub can take a few minutes to serve a fresh push.
