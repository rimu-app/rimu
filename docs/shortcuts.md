# Shortcuts

Settings › Shortcuts has three presets: Gmail, Apple Mail and Outlook.

## Gmail, the default

It uses single keys, which are off while you type:

| Key | Action |
| --- | --- |
| `j` / `k`, Down / Up | Next / previous row |
| Right / Left | Expand / collapse the conversation |
| `n` / `p`, `Shift+N` / `Shift+P` | Next / previous, last / first message in the conversation |
| `o` | Open the selected conversation |
| `Shift+O`, Option-click | Open it in a new tab |
| Double-click | Open it in a window of its own |
| `g` then `i` | Go to All inboxes |
| `x`, `Cmd`-click | Select or deselect |
| `Shift+J` / `Shift+K`, Shift+Down / Up | Extend the selection (also Shift-click) |
| `Cmd+A` | Select all conversations |
| `e` | Archive |
| `#` | Move to Trash; in Trash, delete for good; in the Outbox, cancel |
| `!` | Move to Spam; in Spam, back to the Inbox |
| `b` | Snooze; in Snoozed, back to the Inbox |
| `s` | Star or unstar |
| `Shift+U` / `Shift+I` | Mark unread / read |
| `v` / `l` | Move / add or remove a label (Gmail accounts) |
| `r` / `a` / `f` | Reply / reply all / forward |
| `c`, `Cmd+N` | New message |
| `z`, `Cmd+Z` | Undo; press again to go further back |
| `/` | Search |
| Down | From the search field to the results |
| `Cmd+Return` | On a search result, open it in a new tab |
| `Cmd+S` | Save the search |
| `Cmd+F`, `Cmd+G` / `Shift+Cmd+G` | Find in the open messages, next / previous match |
| `Cmd+1` … `Cmd+8`, `Cmd+9` | The mailbox tab and the mail tabs, the last tab |
| `Cmd+W` | Close the mail tab, or the window |
| `Cmd+P` / `Option+Cmd+P` | Print the message / the conversation |
| `Shift+Cmd+C` / `Option+Cmd+C` | Copy the message / the conversation as Markdown |
| `Shift+Cmd+S`, `Shift+Cmd+H`, `Option+Cmd+U` | Save the message as a file, show its headers, its raw text |
| `Cmd+R` | Receive mail |
| `Cmd+K` | Command palette |
| `Option+Cmd+0` | Activity window |
| Esc | Close the find bar, clear the selection or the search |

## While writing

| Key | Action |
| --- | --- |
| `Cmd+Return`, with Apple Mail's keys `Shift+Cmd+D` | Send |
| Esc | Put dragged recipients back, clear their selection, else close and keep the draft; [Vim mode](#vim-mode) has it first |
| `Cmd+O` | Turn a quick reply into a compose window |
| `Cmd+P` | Preview, in a compose window |
| `Cmd+.` | Zen, in a compose window: the text, with little around it |
| `Option+Cmd+E` | Encrypt the message, or stop that; with a PGP key or S/MIME certificate for the sending address |
| `Cmd+B`, `Cmd+I`, `Cmd+K` | Bold, italic, link |
| `←` at the start of To, Cc or Bcc | Select the last recipient; with Shift the ones before it too |
| `Option+↓`, `Option+↑` | Move the selected recipients to the next or the previous field |
| `Cmd+C`, Backspace | Copy the addresses of the selected recipients, or remove them |

### Vim mode

Settings › Shortcuts turns on Vim's keys for the text of a message, with every
preset. It is off by default. Addresses, the subject, templates and signatures
stay as they are. The settings list the main keys.

Every text opens in Insert. Esc goes to Normal and never closes anything on the
way. In Normal, Esc closes a quick reply, but not a compose window: `Cmd+W` does
that. Keys with Command work in every mode.

`j` and `k` move by the lines on screen, while `dd`, `cc` and `Shift+V` take the
whole paragraph up to its line break. An image counts as one character.

`y` also copies to the clipboard, `d` and `c` do not. `p` pastes what any of the
three took last, `Cmd+V` pastes the clipboard. One stay in Insert is one undo
step, also for `Cmd+Z`.

There are no `:` commands, `/` search, macros, named registers, marks, block
selections or key mappings.

## Apple Mail and Outlook

These presets follow the keys of those apps and have no single keys:

| Action | Apple Mail | Outlook |
| --- | --- | --- |
| Next / previous conversation | Down / Up | Down / Up, `Ctrl+]` / `Ctrl+[` |
| Reply / reply all / forward | `Cmd+R` / `Shift+Cmd+R` / `Shift+Cmd+F` | `Cmd+R` / `Shift+Cmd+R` / `Cmd+J` |
| Archive | `Ctrl+Cmd+A` | `Ctrl+E` |
| Move to Trash | Delete, `Cmd+Delete` | Delete, `Cmd+Delete` |
| Move to Spam / Not Spam | `Shift+Cmd+J` | `Shift+Cmd+J` |
| Snooze / Unsnooze | `Ctrl+B` | `Ctrl+B` |
| Star or unstar | `Shift+Cmd+L` | `Ctrl+5` |
| Mark read / unread | `Shift+Cmd+U` (toggles) | `Cmd+T` / `Shift+Cmd+T` |
| Move | `Ctrl+Cmd+M` | `Shift+Cmd+M` |
| Search | `Option+Cmd+F` | `Option+Cmd+F` |
| Receive mail | `Shift+Cmd+N` | `Ctrl+Cmd+K` |
| Open in a window of its own | `Cmd+O` | `Cmd+O` |
| Send | `Shift+Cmd+D` | `Cmd+Return` |

The other keys with Command are the same in every preset.

## Good to know

- Most commands that have only a single key are also in the menus or the command
  palette.
- With a keyboard layout without Latin letters, such as Russian or Greek,
  shortcuts go by the key's position. So do Vim's keys, but `f`, `t` and `r`
  take the letter really typed.
- Holding a key repeats only what moves about. Archiving and the like act once
  for each press. Vim's keys all repeat, as in Vim: a held `d` deletes lines.
