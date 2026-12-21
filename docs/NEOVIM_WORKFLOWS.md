# Notes and web editing in Zim

Start in the folder you want to work in. Run `zim .` to open its tree immediately, or use `Space e` from the dashboard or a buffer. Press `Esc` to return to Normal mode before using leader keys. Inside Zim, `:help workflows` shows a short key reference.

## Write a dated note

1. In the tree, press `gg` to select the root. Press `a`, type a name such as `20260101.md`, then press Enter. Zim creates the file and puts the keyboard in the editor.
2. Press `Space e` to hide the tree. Press `i` and type front matter, headings and a paragraph. Long lines wrap on screen. The saved paragraph stays on one line until you press Enter.
3. On a fresh line type `[] task`. Press `Esc`, then `yy4p` to make five rows in total. Use `j` and `k` to move by logical lines. The current line shows its absolute number. Other lines show the distance from it.
4. Use `:w` to save. Use `:x` to write if changed and exit. If another buffer has unsaved changes, Zim identifies it. Use `Space b` to return to the previous buffer or `:bn` and `:bp` to cycle.

To use a quick `jk` as Escape, add this line to `~/.config/zim/init.lua` (or `$XDG_CONFIG_HOME/zim/init.lua`) and restart Zim.

```lua
zim.opt.jkescape = true
```

The setting is off by default. When enabled, Insert mode waits up to 300 ms after `j` for a following `k`. A slower pair types both letters. The tree's filename prompt accepts them literally.

## Move an inline module into its own file

For a practice run, open an HTML file with this block at the top. Keep the tree visible.

```html
<script type="module">
const a = 1;
const b = 2;
const c = 3;
const d = 4;
const e = 5;
const f = 6;
const g = 7;
console.log(a + b + c + d + e + f + g);
</script>
```

| Action | Keys |
| --- | --- |
| Select the eight lines inside the tags and copy them | `ggjV7jy` |
| Focus the tree and create a sibling | `Ctrl-W h`, then `a`, type `runtime.js` and press Enter |
| Put the lines below the initial blank line and remove the blank | `pggdd`, then `:w` and Enter |
| Return to the first copied line in the HTML | `Space b` |
| Delete the block and join the two tags without a space | `V7jdkgJ` |
| Insert the attribute before the opening tag's closing angle bracket | `hi`, type ` src="runtime.js"` including the leading space, then `Esc` |
| Save the HTML | `:w` and Enter |

The HTML should now contain `<script type="module" src="runtime.js"></script>`. For manual layout, use `J` to join with spacing or `gJ` to preserve the original spacing. In HTML and JavaScript, Enter carries indentation and adds two spaces after simple opening constructs. `Space f` requests formatting. Without a formatter, Zim reports that in the status line and leaves the text alone.

## Navigate the project

| Keys | Effect |
| --- | --- |
| `Ctrl-W h`, `Ctrl-W l`, `Ctrl-W w` | Move left to the visible tree, right to the editor, or cycle focus |
| `j`, `k`, `h`, `l`, Enter | Move down or up, collapse or go to the parent, expand, toggle a directory or open a file |
| `gg`, `G` | Select the root or the last visible entry |
| `a` | Add a single name in the selected folder or beside the selected file. End with `/` for a directory. Escape cancels. Existing names are protected. |
| `H`, `r` | Toggle dotfiles, ignored paths and undo files, or refresh the tree and Git status |
| `Space e` | Hide or show the tree while keeping expanded folders |
| `Space b`, `:b#`, `:e #` | Switch between the current and previous buffer, keeping edits and cursor positions |
| `K`, `gd`, `Ctrl-O` | Show a JavaScript signature, go to the definition, or jump back |
| `/reference`, `?reference` | Preview a forward or backward literal search with the current match and total highlighted. Enter commits and Escape returns to the starting point. |
| `n`, `N`, `:noh` | Repeat in the same or opposite direction, or clear highlighting |

Lowercase searches also match `compareReference`. Including an uppercase ASCII letter makes the search case-sensitive. A line guide appears at column 80 when there is room. The footer shows the mode, path context, file type and cursor position. In the tree, `[+]` means unsaved changes. Git contributes `M` for changes, `?` for untracked entries, and `i` for ignored entries.

The JavaScript lookup reads source text for top-level named functions and a direct named import from a sibling file, such as `import { total } from "./math.js"`. It prefers edits in open buffers. It handles simple signatures in `.js` and `.mjs` files up to 1 MiB. Package resolution, inferred types and re-exports are outside this lookup. Markdown, HTML, JavaScript and JSON use lightweight syntax highlighting.

The tree lists up to 2,048 visible entries. Git information is best-effort. Browsing still works if Git is unavailable, takes longer than half a second or returns too much output.

## Run the terminal check

From a Zim checkout with Zig 0.16.0, Node.js 22 and Python 3 on macOS or Linux, run the following commands.

```sh
npm ci
zig build -Doptimize=ReleaseSafe
python3 -B scripts/interactive_smoke.py ./zig-out/bin/zim
```

The test drives the release executable through a pseudoterminal using temporary projects and a separate config. It compares the saved JavaScript, HTML and Markdown with the expected text.
