# Web file picker

OPad's attach sheet opens when a page's `<input type="file">` is clicked, or with **Option–Control–A** over a web page or a terminal. On its own it shows **Folio**: Camera Roll, files on this iPad, and SSH hosts over SFTP. Point it at a web app of yours and that app becomes the first tab:

```json
"webFilePicker": { "url": "https://files.example.org", "title": "My Files" }
```

`url` must be `https://`, or `http://` on the iPad itself (`127.0.0.1`, `localhost`). `title` is the tab's label; without it the tab shows the host name. The page uses the shared web sign-in, like every web tile.

Only pages from exactly that origin (scheme, host and port) can hand OPad files. OPad downloads what they name with the iPad's own network access, so messages from any other site are ignored.

## What the page gets

OPad adds these to the URL's query:

| Parameter | Value |
|---|---|
| `mode` | `picker` |
| `bridge` | `opad` |
| `multiple` | `1` or `0` |
| `accept` | The input's `accept` list, or empty |
| `target` | `web` or `terminal` |

## What the page sends

Files picked, or cancel, from the main frame:

```js
webkit.messageHandlers.opadFilePickerResult.postMessage({ action: 'files', files: [file] });
webkit.messageHandlers.opadFilePickerResult.postMessage({ action: 'cancel' });
```

A file copied while the app is open in an ordinary web tile. Cmd+V then attaches it to the focused page or terminal, until something else is copied:

```js
webkit.messageHandlers.opadFileCopy.postMessage(file);
```

A file dragged out of the app while it is open in an ordinary web tile. OPad draws the file under the pointer, marks the tile it is over, and attaches it there on `end`:

```js
webkit.messageHandlers.opadFileDrag.postMessage({ phase: 'start', file, x, y });
webkit.messageHandlers.opadFileDrag.postMessage({ phase: 'move', x, y });
webkit.messageHandlers.opadFileDrag.postMessage({ phase: 'end', x, y, cancelled: false });
```

`x` and `y` are the pointer event's `clientX` and `clientY`. Capture the pointer (`setPointerCapture`), so moves keep coming outside the page. A drop on the app's own tile, on a tile that takes no files, or with `cancelled: true` attaches nothing.

A `file`:

| Field | Meaning |
|---|---|
| `url` | Required. Where the bytes are; may be relative to the page. OPad's download sends no cookies from the page. |
| `name`, `mime`, `size` | Shown, and given to the page that receives the file. |
| `hostPath` | The file's absolute path on the SSH host, if it is already there. |
| `resolveUrl`, `device`, `path` | OPad sends `POST {"device", "path"}` to `resolveUrl`, which puts the file on the host and answers `{"hostPath"}`. |

## Where files go

- **A web page:** in 2 MB pieces, up to 256 MB a file. A clicked input gets its files directly. Dragged files are dropped where you let go, if the page takes drops there. Otherwise they go to the file input beside what you are writing, or else arrive as a paste.
- **An SSH terminal:** the quoted path is typed at the prompt, without Return. OPad tries `hostPath`, then `resolveUrl`, and uses either only if the terminal's own host has that file. Otherwise it uploads to `/tmp/opad-attach/` over SFTP.
- **On-Device Linux:** the file is saved in `Documents/Inbox` (or `Documents/Attachments` if iPadOS refuses) and its `/root/ipad/…` path is typed.
