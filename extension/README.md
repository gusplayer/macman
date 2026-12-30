# Macman: sleeping tabs

An optional extension for Chromium browsers (Brave, Chrome, Arc, Edge). It puts tabs you are not using
to sleep when the Mac runs low on memory. A sleeping tab reloads when you go back to it.

| Free memory | Sleeps tabs unused for |
|---|---|
| under 8 % | 2 minutes |
| under 15 % | 15 minutes |
| any | 4 hours |

It never sleeps the active tab of a window, pinned tabs, tabs playing sound, or tabs the browser marks
as not discardable (for example, a form with unsent text). The number on the icon is how many tabs are
asleep. Click the icon to check right away.

It has no access to the content of your pages and sends nothing anywhere.

## Install

1. Open `chrome://extensions` (or `brave://extensions`) and turn on **Developer mode**.
2. Choose **Load unpacked** and pick this folder.
