-- Client-side Rex config: loaded by init.lua only where this file is linked
-- (REX_CLIENT_HOSTS in lib/constants.sh). Opens no connection itself: Rex.app owns the
-- connections, and rex.server(label) resolves only labels listed by rex.servers().
local LABELS = { "claude", "workstation" }

rex.host{ label = "claude", endpoint = "ssh://claude" }
rex.host{ label = "workstation", endpoint = "ssh://workstation" }

rex.action{
  name = "repo_sessions", -- rex requires [a-z0-9_]+ (spec says repo-sessions)
  title = "Recreate repo Claude sessions",
  run = function(ctx, args)
    local known = {}
    for _, s in ipairs(rex.servers()) do known[s.label or s] = true end
    local failed = {}
    for _, label in ipairs(LABELS) do
      if not known[label] then
        failed[#failed + 1] = label .. " (not connected)"
      else
        local ok, err = pcall(function()
          rex.server(label).call("session.create", {
            label = "repo-sessions-run",
            initial_windows = {
              {
                window_label = "repo-sessions",
                layout = rex.layout.block{
                  flavor = "com.superlogical.terminal.shell",
                  options = {
                    command = { "sh", "-c", 'exec "${HOME}/.local/bin/repo-session" --detached --all' },
                    exit = { on_completion = false },
                  },
                },
              },
            },
          })
        end)
        if not ok then failed[#failed + 1] = label .. ": " .. tostring(err) end
      end
    end
    if #failed > 0 then error("repo-sessions failed: " .. table.concat(failed, "; "), 0) end
  end,
}
