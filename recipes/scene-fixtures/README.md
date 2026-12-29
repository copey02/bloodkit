# Scenes that answer from files

`bk look mac --scene many` starts an app with `BK_LOOK_SCENE=many`. In a scene, this app reads `fixtures/many/stories.json` in
place of asking its server. The picture is the same every time, needs no network, and shows nothing of yours.

One function in `src/state.blood` knows about scenes:

```blood
pub fn feed_url(scene: str, fixtures: str) -> str {
    if scene == "" { "https://example.com/stories.json" } else { "file://${fixtures}/${scene}/stories.json" }
}
```

`fx.net_get` reads `file:` addresses too, so everything after it is what people get: the request, the loading page, the
decoding and the page for an error. A scene whose file is missing shows that error. It never asks the server.

| Scene | What it shows |
|---|---|
| `many` | A list with a long title, one without an author, and one in Japanese |
| `empty` | The page for no stories |
| `broken` | An answer that ends in the middle |
| any other name | A file that can't be read, which stands in for a server that can't be reached |

## Run it

From this folder in a BloodKit checkout. The app gets the folder of its fixtures as a full path:

```sh
export SCENE_FIXTURES="$PWD/fixtures"
../../bin/bk look mac --bloodkit ../.. --scene many             # light and dark, narrow and wide
../../bin/bk look mac --bloodkit ../.. --scene many --record    # every frame that changes while it starts
BK_LOOK_SCENE=empty ../../bin/bk dev mac --bloodkit ../..       # goes on running, for bk a11y and bk act
SIMCTL_CHILD_SCENE_FIXTURES="$SCENE_FIXTURES" ../../bin/bk look ios --bloodkit ../.. --scene many
```

In an app of your own, `--bloodkit` isn't needed. `bk audit` carries out no effect, so it sees the page that loads. The tests
audit the pages that come after it, with `assert_audit_clean`.

## In your app

- Give each request a file, and each scene a folder. Records with a date need a fixed one.
- An app with a worker does the same where the worker sends its request: read the file there with `std.sys.Fs`.
- `bk look` gives the app an empty home folder. `bk dev` doesn't, so don't save in a scene what you wouldn't save otherwise.
