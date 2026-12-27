-- Quarto resolves include shortcodes before pre-render creates the examples.
-- Insert the generated HTML when Pandoc renders the page.
function Div(block)
  local name = block.attributes["data-fragment"]
  if name then
    local file = assert(io.open("_generated/" .. name .. ".html"))
    local html = file:read("*a")
    file:close()
    return pandoc.RawBlock("html", html)
  end
end
