rex.set("resume.trust.claude.dir", "~/git-repos/personal")
rex.set("resume.trust.claude.flags.--remote-control", "keep")
rex.set("resume.trust.claude.flags.--name", { "keep", values = 1 })

-- Rex config migrated from ~/.tmux.conf (prefix ctrl+a).
-- iTerm2 had no key bindings to migrate.

-- ~/.tmux.conf:4 bind-key C-a send-prefix
rex.bind("ctrl+a>ctrl+a", "pane.send_key", { key = "ctrl+a" })

-- ~/.tmux.conf:7-10 pane focus without prefix
rex.bind("alt+left", "pane.focus", { direction = "left" })
rex.bind("alt+right", "pane.focus", { direction = "right" })
rex.bind("alt+up", "pane.focus", { direction = "up" })
rex.bind("alt+down", "pane.focus", { direction = "down" })

-- ~/.tmux.conf:13-14 tab switching without prefix
rex.bind("shift+left", "client.tab.previous")
rex.bind("shift+right", "client.tab.next")

-- ~/.tmux.conf:20-21 splits
rex.bind("ctrl+a>v", "pane.split", { direction = "right" })
rex.bind("ctrl+a>h", "pane.split", { direction = "down" })

-- ~/.tmux.conf:25 reload config
rex.bind("ctrl+a>r", "client.config.reload")

-- clients.lua is linked only on REX_CLIENT_HOSTS; an error inside it still fails the config.
-- Loaded last so a broken clients.lua cannot drop the bindings above.
local ok, err = pcall(require, "clients")
if not ok and not (tostring(err):find("clients", 1, true) and tostring(err):find("not found", 1, true)) then error(err, 0) end
