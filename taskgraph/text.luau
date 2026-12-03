-- UTF-8 aware string helpers shared by the model, the activity reader and the views.
-- Luau patterns have no alternation or case-insensitive flag, so the regexes of the original are spelled out here.

local Text = {}

--- Code points in `s` (bytes when it is not valid UTF-8).
function Text.len(s: string): number
	return utf8.len(s) or #s
end

--- The first `n` code points of `s`.
function Text.head(s: string, n: number): string
	if n <= 0 then
		return ""
	end
	local ok, offset = pcall(utf8.offset, s, n + 1)
	if ok and offset then
		return string.sub(s, 1, offset - 1)
	end
	return s
end

function Text.trim(s: string): string
	return (string.gsub(s, "^%s+", ""):gsub("%s+$", ""))
end

function Text.trimEnd(s: string): string
	return (string.gsub(s, "%s+$", ""))
end

--- Whitespace runs collapsed to one space, trimmed.
function Text.squash(s: string): string
	return Text.trim((string.gsub(s, "%s+", " ")))
end

--- `s` cut to `limit` code points, ending with an ellipsis when cut.
function Text.clip(s: string, limit: number): string
	if Text.len(s) <= limit then
		return s
	end
	return Text.trimEnd(Text.head(s, limit - 1)) .. "…"
end

--- Removes every `<tag ...>...</tag>` block, case-insensitively (as `/<tag\b[^>]*>[\s\S]*?<\/tag>/gi`).
function Text.stripTag(s: string, tag: string): string
	local open = "<" .. tag
	local close = "</" .. tag .. ">"
	local out = s
	local from = 1
	while true do
		local lower = string.lower(out)
		local a = string.find(lower, open, from, true)
		if not a then
			break
		end
		local after = string.sub(lower, a + #open, a + #open)
		-- `\b`: the tag name must end here.
		if after ~= "" and not string.find(after, "[%s>/]") then
			from = a + 1
			continue
		end
		local _, b = string.find(lower, close, a + #open, true)
		if not b then
			break
		end
		out = string.sub(out, 1, a - 1) .. " " .. string.sub(out, b + 1)
		from = a + 1
	end
	return out
end

--- Removes fenced code blocks (```...```).
function Text.stripFences(s: string): string
	local out = s
	while true do
		local a = string.find(out, "```", 1, true)
		if not a then
			break
		end
		local b = string.find(out, "```", a + 3, true)
		if not b then
			break
		end
		out = string.sub(out, 1, a - 1) .. " " .. string.sub(out, b + 3)
	end
	return out
end

--- True for CJK, Hangul and full-width code points (the original's `[　-鿿가-힯＀-￯]`).
function Text.isWide(code: number): boolean
	return (code >= 0x3000 and code <= 0x9FFF) or (code >= 0xAC00 and code <= 0xD7AF) or (code >= 0xFF00 and code <= 0xFFEF)
end

--- Compact token counts: 1.2K, 3.4M, 1.05B.
function Text.tokens(value: number): string
	if value >= 1e9 then
		return string.format("%.2fB", value / 1e9)
	elseif value >= 1e6 then
		return string.format("%.1fM", value / 1e6)
	elseif value >= 1e3 then
		return string.format("%.1fK", value / 1e3)
	end
	return tostring(math.floor(value))
end

function Text.duration(ms: number): string
	local seconds = math.max(0, math.floor(ms / 1000 + 0.5))
	if seconds < 60 then
		return `{seconds}s`
	end
	local minutes = seconds // 60
	if minutes < 60 then
		return `{minutes}m {seconds % 60}s`
	end
	return `{minutes // 60}h {minutes % 60}m`
end

return Text
