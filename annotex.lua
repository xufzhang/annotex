-- annotex.lua
-- Pure-Lua vector PDF inspection and sentence bounding-box locator for the
-- `annotex` LaTeX package (LuaLaTeX).
--
-- Copyright (c) 2026 Xufeng Zhang <zhang.xufeng@foxmail.com>
-- Licensed under the LaTeX Project Public License (LPPL) version 1.3c or later.
-- https://www.latex-project.org/lppl.txt
--
-- Requires no external binaries and no --shell-escape under LuaLaTeX:
-- uses LuaTeX's built-in `pdfe` and `pdfscanner` libraries directly.

local M = {}

M.version = "1.0.0"

-- Cache parsed page models: cache[abs_or_rel_path][page_num] = page_data
local page_cache = {}
local doc_meta_cache = {}

--------------------------------------------------------------------------------
-- 1. UTF-8 and Unicode helpers
--------------------------------------------------------------------------------

local function is_cjk_cp(cp)
  return (cp >= 0x4E00 and cp <= 0x9FFF)
      or (cp >= 0x3400 and cp <= 0x4DBF)
      or (cp >= 0x20000 and cp <= 0x2A6DF)
      or (cp >= 0x3000 and cp <= 0x303F) -- CJK punctuation
      or (cp >= 0x3040 and cp <= 0x30FF) -- Hiragana / Katakana
      or (cp >= 0xAC00 and cp <= 0xD7AF) -- Hangul
      or (cp >= 0xFF00 and cp <= 0xFFEF) -- Fullwidth forms
end

local function is_latin_letter_cp(cp)
  return (cp >= 0x41 and cp <= 0x5A)
      or (cp >= 0x61 and cp <= 0x7A)
      or (cp >= 0xC0 and cp <= 0x024F)
end

local function is_space_cp(cp)
  return cp == 0x20 or cp == 0x09 or cp == 0x0A or cp == 0x0D
      or cp == 0x00A0 or cp == 0x1680
      or (cp >= 0x2000 and cp <= 0x200A)
      or cp == 0x202F or cp == 0x205F or cp == 0x3000
end

local function cp_to_utf8(cp)
  if not cp or cp <= 0 or cp > 0x10FFFF then
    return ""
  end
  if cp >= 0xD800 and cp <= 0xDFFF then
    return ""
  end
  return utf8.char(cp)
end

local function utf16be_hex_to_utf8(hex)
  hex = hex:gsub("%s+", "")
  if #hex == 0 then return "" end
  -- Pad odd nibble length if malformed
  if (#hex % 2) == 1 then hex = "0" .. hex end
  if #hex == 2 then
    return cp_to_utf8(tonumber(hex, 16))
  end
  local units = {}
  for i = 1, #hex, 4 do
    local chunk = hex:sub(i, i + 3)
    if #chunk < 4 then
      chunk = chunk .. string.rep("0", 4 - #chunk)
    end
    units[#units + 1] = tonumber(chunk, 16)
  end
  local out = {}
  local i = 1
  while i <= #units do
    local u = units[i]
    if u >= 0xD800 and u <= 0xDBFF and i < #units then
      local lo = units[i + 1]
      if lo >= 0xDC00 and lo <= 0xDFFF then
        local cp = 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00)
        out[#out + 1] = cp_to_utf8(cp)
        i = i + 2
      else
        i = i + 1
      end
    else
      out[#out + 1] = cp_to_utf8(u)
      i = i + 1
    end
  end
  return table.concat(out)
end

local function increment_utf16be_hex(hex, delta)
  hex = hex:gsub("%s+", "")
  if delta == 0 then return utf16be_hex_to_utf8(hex) end
  if #hex <= 4 then
    local val = (tonumber(hex, 16) or 0) + delta
    return cp_to_utf8(val)
  end
  -- Multi-code-unit string: increment last 16-bit code unit
  local prefix = hex:sub(1, #hex - 4)
  local tail = (tonumber(hex:sub(#hex - 3), 16) or 0) + delta
  local new_hex = prefix .. string.format("%04X", tail & 0xFFFF)
  return utf16be_hex_to_utf8(new_hex)
end

local LIGATURE_MAP = {
  [0xFB00] = "ff",
  [0xFB01] = "fi",
  [0xFB02] = "fl",
  [0xFB03] = "ffi",
  [0xFB04] = "ffl",
  [0xFB05] = "st",
  [0xFB06] = "st",
}

local CHAR_NORM_MAP = {
  [0x2018] = "'",  -- left single quote
  [0x2019] = "'",  -- right single quote
  [0x201A] = "'",  -- single low-9 quote
  [0x201B] = "'",  -- single high-reversed-9 quote
  [0x201C] = '"',  -- left double quote
  [0x201D] = '"',  -- right double quote
  [0x201E] = '"',  -- double low-9 quote
  [0x201F] = '"',  -- double high-reversed-9 quote
  [0x2010] = "-",  -- hyphen
  [0x2011] = "-",  -- non-breaking hyphen
  [0x2212] = "-",  -- minus sign
  [0x00AD] = "",   -- soft hyphen
  [0x200B] = "",   -- zero width space
  [0x200C] = "",   -- ZWNJ
  [0x200D] = "",   -- ZWJ
  [0xFEFF] = "",   -- BOM
}

local function normalize_cp_to_str(cp, relaxed)
  if LIGATURE_MAP[cp] then
    return LIGATURE_MAP[cp]
  end
  if CHAR_NORM_MAP[cp] ~= nil then
    return CHAR_NORM_MAP[cp]
  end
  if relaxed and (cp == 0x2013 or cp == 0x2014) then
    return "-"
  end
  if is_space_cp(cp) then
    return " "
  end
  return utf8.char(cp)
end

local function lowercase_ascii_utf8(s)
  -- Lowercase ASCII A-Z (fast and safe for all UTF-8 multi-byte sequences)
  return (s:gsub("[A-Z]", string.lower))
end

local function unescape_tex_query(q)
  -- Allow users to write standard LaTeX escapes like \%, \&, \$, \_, \# in \atxquote
  q = q:gsub("\\([%%&$_#{}])", "%1")
  q = q:gsub("``", '"')
  q = q:gsub("''", '"')
  q = q:gsub("~", " ")
  return q
end

local function normalize_query(q, ignore_case, relaxed)
  q = unescape_tex_query(q)
  local out = {}
  local prev_space = true
  local prev_cjk = false
  for _, cp in utf8.codes(q) do
    local s = normalize_cp_to_str(cp, relaxed)
    if s == " " then
      if not prev_space and not prev_cjk then
        out[#out + 1] = " "
        prev_space = true
      end
    elseif s ~= "" then
      local cur_cjk = is_cjk_cp(cp)
      if cur_cjk and prev_space and #out > 0 and out[#out] == " " then
        out[#out] = nil
      end
      out[#out + 1] = s
      prev_space = false
      prev_cjk = cur_cjk
    end
  end
  if #out > 0 and out[#out] == " " then
    out[#out] = nil
  end
  local res = table.concat(out)
  if ignore_case then
    res = lowercase_ascii_utf8(res)
  end
  return res
end

--------------------------------------------------------------------------------
-- 2. Adobe Glyph Name & Standard Encoding tables (fallback when no ToUnicode)
--------------------------------------------------------------------------------

local AGL = {
  space = " ", exclam = "!", quotedbl = '"', numbersign = "#", dollar = "$",
  percent = "%", ampersand = "&", quotesingle = "'", quoteright = "'",
  quoteleft = "'", parenleft = "(", parenright = ")", asterisk = "*",
  plus = "+", comma = ",", hyphen = "-", period = ".", slash = "/",
  zero = "0", one = "1", two = "2", three = "3", four = "4",
  five = "5", six = "6", seven = "7", eight = "8", nine = "9",
  colon = ":", semicolon = ";", less = "<", equal = "=", greater = ">",
  question = "?", at = "@", bracketleft = "[", backslash = "\\",
  bracketright = "]", asciicircum = "^", underscore = "_", grave = "`",
  braceleft = "{", bar = "|", braceright = "}", asciitilde = "~",
  -- Ligatures & common typographic glyphs
  ff = "ff", fi = "fi", fl = "fl", ffi = "ffi", ffl = "ffl",
  endash = "\u{2013}", emdash = "\u{2014}", minus = "-",
  quotedblleft = '"', quotedblright = '"', quotedblbase = '"',
  guillemotleft = "\u{00AB}", guillemotright = "\u{00BB}",
  guilsinglleft = "\u{2039}", guilsinglright = "\u{203A}",
  bullet = "\u{2022}", ellipsis = "\u{2026}",
  dagger = "\u{2020}", daggerdbl = "\u{2021}",
  section = "\u{00A7}", paragraph = "\u{00B6}",
  copyright = "\u{00A9}", registered = "\u{00AE}", trademark = "\u{2122}",
  degree = "\u{00B0}", plusminus = "\u{00B1}", multiply = "\u{00D7}",
  divide = "\u{00F7}", periodcentered = "\u{00B7}",
  sterling = "\u{00A3}", yen = "\u{00A5}", Euro = "\u{20AC}",
  cent = "\u{00A2}",
  -- Accented Latin
  Agrave = "\u{00C0}", Aacute = "\u{00C1}", Acircumflex = "\u{00C2}",
  Atilde = "\u{00C3}", Adieresis = "\u{00C4}", Aring = "\u{00C5}",
  AE = "\u{00C6}", Ccedilla = "\u{00C7}", Egrave = "\u{00C8}",
  Eacute = "\u{00C9}", Ecircumflex = "\u{00CA}", Edieresis = "\u{00CB}",
  Igrave = "\u{00CC}", Iacute = "\u{00CD}", Icircumflex = "\u{00CE}",
  Idieresis = "\u{00CF}", Ntilde = "\u{00D1}", Ograve = "\u{00D2}",
  Oacute = "\u{00D3}", Ocircumflex = "\u{00D4}", Otilde = "\u{00D5}",
  Odieresis = "\u{00D6}", Oslash = "\u{00D8}", Ugrave = "\u{00D9}",
  Uacute = "\u{00DA}", Ucircumflex = "\u{00DB}", Udieresis = "\u{00DC}",
  Yacute = "\u{00DD}", germandbls = "\u{00DF}",
  agrave = "\u{00E0}", aacute = "\u{00E1}", acircumflex = "\u{00E2}",
  atilde = "\u{00E3}", adieresis = "\u{00E4}", aring = "\u{00E5}",
  ae = "\u{00E6}", ccedilla = "\u{00E7}", egrave = "\u{00E8}",
  eacute = "\u{00E9}", ecircumflex = "\u{00EA}", edieresis = "\u{00EB}",
  igrave = "\u{00EC}", iacute = "\u{00ED}", icircumflex = "\u{00EE}",
  idieresis = "\u{00EF}", ntilde = "\u{00F1}", ograve = "\u{00F2}",
  oacute = "\u{00F3}", ocircumflex = "\u{00F4}", otilde = "\u{00F5}",
  odieresis = "\u{00F6}", oslash = "\u{00F8}", ugrave = "\u{00F9}",
  uacute = "\u{00FA}", ucircumflex = "\u{00FB}", udieresis = "\u{00FC}",
  yacute = "\u{00FD}", ydieresis = "\u{00FF}",
  dotlessi = "i", OE = "OE", oe = "oe",
  -- Common Greek
  alpha = "\u{03B1}", beta = "\u{03B2}", gamma = "\u{03B3}", delta = "\u{03B4}",
  epsilon = "\u{03B5}", zeta = "\u{03B6}", eta = "\u{03B7}", theta = "\u{03B8}",
  iota = "\u{03B9}", kappa = "\u{03BA}", lambda = "\u{03BB}", mu = "\u{03BC}",
  nu = "\u{03BD}", xi = "\u{03BE}", pi = "\u{03C0}", rho = "\u{03C1}",
  sigma = "\u{03C3}", tau = "\u{03C4}", upsilon = "\u{03C5}", phi = "\u{03C6}",
  chi = "\u{03C7}", psi = "\u{03C8}", omega = "\u{03C9}",
  Gamma = "\u{0393}", Delta = "\u{0394}", Theta = "\u{0398}", Lambda = "\u{039B}",
  Xi = "\u{039E}", Pi = "\u{03A0}", Sigma = "\u{03A3}", Phi = "\u{03A6}",
  Psi = "\u{03A8}", Omega = "\u{03A9}",
}

local function glyph_name_to_utf8(name)
  if not name or name == "" or name == ".notdef" then return "" end
  if #name == 1 then return name end
  if AGL[name] then return AGL[name] end
  -- Strip suffix after dot (e.g., "a.sc", "f_i.liga")
  local base = name:match("^([^%.]+)")
  if base and AGL[base] then return AGL[base] end
  -- Handle uniXXXX or uniXXXXYYYY
  local uni = base and base:match("^uni([0-9A-Fa-f]+)$")
  if uni and (#uni % 4) == 0 then
    return utf16be_hex_to_utf8(uni)
  end
  -- Handle uXXXX / uXXXXX
  local uhex = base and base:match("^u([0-9A-Fa-f]+)$")
  if uhex and #uhex >= 4 and #uhex <= 6 then
    return cp_to_utf8(tonumber(uhex, 16))
  end
  -- Underscore-joined ligatures like f_i, f_f_l
  if base and base:find("_") then
    local parts = {}
    for part in base:gmatch("[^_]+") do
      parts[#parts + 1] = glyph_name_to_utf8(part)
    end
    return table.concat(parts)
  end
  return ""
end

local WINANSI_EXTRA = {
  [0x80] = "\u{20AC}", [0x82] = "\u{201A}", [0x83] = "\u{0192}",
  [0x84] = "\u{201E}", [0x85] = "\u{2026}", [0x86] = "\u{2020}",
  [0x87] = "\u{2021}", [0x88] = "\u{02C6}", [0x89] = "\u{2030}",
  [0x8A] = "\u{0160}", [0x8B] = "\u{2039}", [0x8C] = "\u{0152}",
  [0x8E] = "\u{017D}", [0x91] = "\u{2018}", [0x92] = "\u{2019}",
  [0x93] = "\u{201C}", [0x94] = "\u{201D}", [0x95] = "\u{2022}",
  [0x96] = "\u{2013}", [0x97] = "\u{2014}", [0x98] = "\u{02DC}",
  [0x99] = "\u{2122}", [0x9A] = "\u{0161}", [0x9B] = "\u{203A}",
  [0x9C] = "\u{0153}", [0x9E] = "\u{017E}", [0x9F] = "\u{0178}",
}

--------------------------------------------------------------------------------
-- 3. ToUnicode CMap parser
--------------------------------------------------------------------------------

local function parse_tounicode_cmap(data)
  local cmap = {
    codespaces = {},  -- list of {len, lo, hi}
    map = {},         -- map[byte_len][code_int] = utf8_string
  }
  if not data or #data == 0 then return cmap end

  -- 1) Codespace ranges
  for block in data:gmatch("begincodespacerange(.-)endcodespacerange") do
    for lo_hex, hi_hex in block:gmatch("<([0-9A-Fa-f]+)>%s*<([0-9A-Fa-f]+)>") do
      local blen = math.floor(#lo_hex / 2)
      if blen < 1 then blen = 1 end
      cmap.codespaces[#cmap.codespaces + 1] = {
        len = blen,
        lo = tonumber(lo_hex, 16) or 0,
        hi = tonumber(hi_hex, 16) or 0,
      }
      cmap.map[blen] = cmap.map[blen] or {}
    end
  end

  -- 2) bfchar entries
  for block in data:gmatch("beginbfchar(.-)endbfchar") do
    for src_hex, dst_hex in block:gmatch("<([0-9A-Fa-f]+)>%s*<([0-9A-Fa-f]+)>") do
      local blen = math.max(1, math.floor(#src_hex / 2))
      local code = tonumber(src_hex, 16)
      if code then
        cmap.map[blen] = cmap.map[blen] or {}
        cmap.map[blen][code] = utf16be_hex_to_utf8(dst_hex)
      end
    end
  end

  -- 3) bfrange entries (both direct <dst> and array [<dst1> <dst2> ...])
  for block in data:gmatch("beginbfrange(.-)endbfrange") do
    local pos = 1
    while true do
      local s_idx, e_idx, lo_hex, hi_hex =
        block:find("<([0-9A-Fa-f]+)>%s*<([0-9A-Fa-f]+)>", pos)
      if not s_idx then break end
      local blen = math.max(1, math.floor(#lo_hex / 2))
      local lo = tonumber(lo_hex, 16)
      local hi = tonumber(hi_hex, 16)
      cmap.map[blen] = cmap.map[blen] or {}

      local after = block:match("^%s*(.)", e_idx + 1)
      if after == "[" then
        local arr_start, arr_end, arr_body = block:find("%[(.-)%]", e_idx + 1)
        if arr_start then
          local c = lo
          for dst_hex in arr_body:gmatch("<([0-9A-Fa-f]+)>") do
            if c <= hi then
              cmap.map[blen][c] = utf16be_hex_to_utf8(dst_hex)
            end
            c = c + 1
          end
          pos = arr_end + 1
        else
          pos = e_idx + 1
        end
      else
        local d_start, d_end, dst_hex = block:find("<([0-9A-Fa-f]+)>", e_idx + 1)
        if d_start and lo and hi then
          -- Safety cap against huge malformed ranges
          local limit = math.min(hi, lo + 65535)
          for c = lo, limit do
            cmap.map[blen][c] = increment_utf16be_hex(dst_hex, c - lo)
          end
          pos = d_end + 1
        else
          pos = e_idx + 1
        end
      end
    end
  end

  -- Sort codespaces by byte length ascending for greedy prefix match
  table.sort(cmap.codespaces, function(a, b) return a.len < b.len end)
  return cmap
end

--------------------------------------------------------------------------------
-- 4. PDF Font inspection via pdfe
--------------------------------------------------------------------------------

local function safe_read_stream(stream)
  if not stream then return nil end
  local ok, data = pcall(pdfe.readwholestream, stream, true)
  if ok and type(data) == "string" then
    return data
  end
  return nil
end

local function load_font_info(fdict)
  local info = {
    subtype = "Type1",
    is_cid = false,
    tounicode = nil,
    encoding_name = nil,
    differences = {},
    first_char = 0,
    widths = {},
    w_ranges = {},
    default_width = 500,
    ascent = 750,
    descent = -250,
    type3_scale = 1.0,
    base_font = "",
  }
  if not fdict then return info end

  local ok_sub, subtype = pcall(function() return fdict.Subtype end)
  if ok_sub and subtype then info.subtype = tostring(subtype) end
  local ok_bf, bf = pcall(function() return fdict.BaseFont end)
  if ok_bf and bf then info.base_font = tostring(bf) end

  -- ToUnicode stream
  local ok_tu, tu_stream = pcall(function() return fdict.ToUnicode end)
  if ok_tu and tu_stream then
    local data = safe_read_stream(tu_stream)
    if data then
      info.tounicode = parse_tounicode_cmap(data)
    end
  end

  if info.subtype == "Type0" then
    info.is_cid = true
    info.default_width = 1000
    local ok_enc, enc = pcall(function() return fdict.Encoding end)
    if ok_enc and type(enc) == "string" then
      info.encoding_name = enc
    end
    local ok_df, df_arr = pcall(function() return fdict.DescendantFonts end)
    if ok_df and df_arr then
      local ok_d1, df = pcall(function() return df_arr[1] end)
      if ok_d1 and df then
        local ok_dw, dw = pcall(function() return df.DW end)
        if ok_dw and type(dw) == "number" then info.default_width = dw end
        local ok_w, w_arr = pcall(function() return df.W end)
        if ok_w and w_arr then
          local n = #w_arr
          local i = 1
          while i <= n do
            local c = w_arr[i]
            local nxt = w_arr[i + 1]
            if type(c) == "number" then
              if nxt and pdfe.type(nxt) == "pdfe.array" then
                local m = #nxt
                for k = 1, m do
                  local wv = nxt[k]
                  if type(wv) == "number" then
                    info.widths[c + k - 1] = wv
                  end
                end
                i = i + 2
              elseif type(nxt) == "number" then
                local wv = w_arr[i + 2]
                if type(wv) == "number" then
                  info.w_ranges[#info.w_ranges + 1] = { c, nxt, wv }
                end
                i = i + 3
              else
                i = i + 1
              end
            else
              i = i + 1
            end
          end
        end
        local ok_fd, fd = pcall(function() return df.FontDescriptor end)
        if ok_fd and fd then
          local asc = fd.Ascent
          local desc = fd.Descent
          if type(asc) == "number" and asc > 0 then info.ascent = asc end
          if type(desc) == "number" and desc < 0 then info.descent = desc end
        end
      end
    end
  else
    -- Simple font: Type1, TrueType, MMType1, Type3
    info.is_cid = false
    info.default_width = 500
    local ok_fc, fc = pcall(function() return fdict.FirstChar end)
    if ok_fc and type(fc) == "number" then info.first_char = fc end

    if info.subtype == "Type3" then
      local ok_fm, fm = pcall(function() return fdict.FontMatrix end)
      if ok_fm and fm and type(fm[1]) == "number" and fm[1] ~= 0 then
        info.type3_scale = fm[1] * 1000.0
      end
    end

    local ok_w, w_arr = pcall(function() return fdict.Widths end)
    if ok_w and w_arr then
      local n = #w_arr
      for i = 1, n do
        local wv = w_arr[i]
        if type(wv) == "number" then
          info.widths[info.first_char + i - 1] = wv * info.type3_scale
        end
      end
    end

    local ok_fd, fd = pcall(function() return fdict.FontDescriptor end)
    if ok_fd and fd then
      local mw = fd.MissingWidth
      if type(mw) == "number" and mw > 0 then info.default_width = mw end
      local asc = fd.Ascent
      local desc = fd.Descent
      if type(asc) == "number" and asc > 0 then info.ascent = asc end
      if type(desc) == "number" and desc < 0 then info.descent = desc end
    end

    local ok_enc, enc = pcall(function() return fdict.Encoding end)
    if ok_enc and enc then
      if type(enc) == "string" then
        info.encoding_name = enc
      elseif pdfe.type(enc) == "pdfe.dictionary" then
        local ok_be, be = pcall(function() return enc.BaseEncoding end)
        if ok_be and type(be) == "string" then info.encoding_name = be end
        local ok_diff, diff = pcall(function() return enc.Differences end)
        if ok_diff and diff then
          local code = 0
          local n = #diff
          for i = 1, n do
            local item = diff[i]
            if type(item) == "number" then
              code = item
            elseif type(item) == "string" then
              info.differences[code] = glyph_name_to_utf8(item)
              code = code + 1
            end
          end
        end
      end
    end
  end

  -- Clamp visual ascent/descent to reasonable highlight bounds
  if info.ascent < 550 then info.ascent = 720 end
  if info.ascent > 1050 then info.ascent = 900 end
  if info.descent > -100 then info.descent = -220 end
  if info.descent < -400 then info.descent = -280 end

  return info
end

local function font_get_width(finfo, code)
  local w = finfo.widths[code]
  if w ~= nil then return w end
  for i = 1, #finfo.w_ranges do
    local r = finfo.w_ranges[i]
    if code >= r[1] and code <= r[2] then
      return r[3]
    end
  end
  return finfo.default_width
end

local function decode_simple_byte(finfo, b)
  if finfo.differences[b] ~= nil then
    return finfo.differences[b]
  end
  if b >= 32 and b <= 126 then
    return string.char(b)
  end
  if finfo.encoding_name == "WinAnsiEncoding" or not finfo.encoding_name then
    if WINANSI_EXTRA[b] then return WINANSI_EXTRA[b] end
    if b >= 0xA0 and b <= 0xFF then return cp_to_utf8(b) end
  end
  -- TeX OT1 classic ligatures fallback when ToUnicode is absent
  if finfo.base_font:find("CM") or finfo.base_font:find("LM") then
    local ot1 = {
      [11] = "ff", [12] = "fi", [13] = "fl", [14] = "ffi", [15] = "ffl",
      [16] = "i", [17] = "j", [25] = "\u{00DF}", [26] = "\u{00E6}", [27] = "\u{0153}",
    }
    if ot1[b] then return ot1[b] end
  end
  return ""
end

local function decode_pdf_string(finfo, raw)
  local glyphs = {} -- list of {code, blen, text, width}
  local n = #raw
  local i = 1
  local cmap = finfo.tounicode

  while i <= n do
    local matched_len = nil
    local matched_code = nil

    if cmap and #cmap.codespaces > 0 then
      for _, cs in ipairs(cmap.codespaces) do
        if i + cs.len - 1 <= n then
          local code = 0
          for k = 0, cs.len - 1 do
            code = (code << 8) | raw:byte(i + k)
          end
          if code >= cs.lo and code <= cs.hi then
            matched_len = cs.len
            matched_code = code
            break
          end
        end
      end
    end

    if not matched_len then
      if finfo.is_cid and (i + 1) <= n then
        matched_len = 2
        matched_code = (raw:byte(i) << 8) | raw:byte(i + 1)
      else
        matched_len = 1
        matched_code = raw:byte(i)
      end
    end

    local txt = nil
    if cmap and cmap.map[matched_len] then
      txt = cmap.map[matched_len][matched_code]
    end
    if txt == nil then
      if matched_len == 1 then
        txt = decode_simple_byte(finfo, matched_code)
      else
        -- Fallback for Identity-H ASCII/Unicode CID if ToUnicode missing
        if matched_code >= 32 and matched_code <= 126 then
          txt = string.char(matched_code)
        else
          txt = ""
        end
      end
    end

    glyphs[#glyphs + 1] = {
      code = matched_code,
      blen = matched_len,
      text = txt,
      width = font_get_width(finfo, matched_code),
    }
    i = i + matched_len
  end

  return glyphs
end

--------------------------------------------------------------------------------
-- 5. 2D Affine Matrix helpers (PDF row-vector convention [a b c d e f])
--    [ x' y' 1 ] = [ x y 1 ] * [ a b 0 ; c d 0 ; e f 1 ]
--------------------------------------------------------------------------------

local function mat_id()
  return { 1, 0, 0, 1, 0, 0 }
end

local function mat_copy(m)
  return { m[1], m[2], m[3], m[4], m[5], m[6] }
end

-- Multiply A * B in PDF row-vector order (apply A first, then B)
local function mat_mul(A, B)
  return {
    A[1]*B[1] + A[2]*B[3],
    A[1]*B[2] + A[2]*B[4],
    A[3]*B[1] + A[4]*B[3],
    A[3]*B[2] + A[4]*B[4],
    A[5]*B[1] + A[6]*B[3] + B[5],
    A[5]*B[2] + A[6]*B[4] + B[6],
  }
end

local function mat_apply(m, x, y)
  return m[1]*x + m[3]*y + m[5], m[2]*x + m[4]*y + m[6]
end

--------------------------------------------------------------------------------
-- 6. PDF Page Geometry & Content Stream Extraction
--------------------------------------------------------------------------------

local function get_inherited_box(page, key)
  local box = pdfe.getbox(page, key)
  if box then return box end
  local cur = page
  local guard = 0
  while cur and guard < 32 do
    guard = guard + 1
    local ok, parent = pcall(function() return cur.Parent end)
    if not ok or not parent then break end
    box = pdfe.getbox(parent, key)
    if box then return box end
    cur = parent
  end
  return nil
end

local function get_inherited_field(page, key)
  local cur = page
  local guard = 0
  while cur and guard < 32 do
    guard = guard + 1
    local ok, val = pcall(function() return cur[key] end)
    if ok and val ~= nil then return val end
    local okp, parent = pcall(function() return cur.Parent end)
    if not okp or not parent then break end
    cur = parent
  end
  return nil
end

local function make_page_coord_mapper(box, rotate)
  local llx, lly, urx, ury = box[1], box[2], box[3], box[4]
  local bw = urx - llx
  local bh = ury - lly
  if bw == 0 then bw = 1 end
  if bh == 0 then bh = 1 end
  rotate = ((rotate or 0) % 360 + 360) % 360

  local disp_w, disp_h
  if rotate == 90 or rotate == 270 then
    disp_w, disp_h = bh, bw
  else
    disp_w, disp_h = bw, bh
  end

  local mapper = function(px, py)
    local dx = px - llx
    local dy = py - lly
    if rotate == 90 then
      -- 90 deg CW: user (0,0) -> top-left, +y -> +u, +x -> +v
      return dy / bh, dx / bw
    elseif rotate == 180 then
      return (bw - dx) / bw, dy / bh
    elseif rotate == 270 then
      return (bh - dy) / bh, (bw - dx) / bw
    else
      return dx / bw, 1.0 - (dy / bh)
    end
  end
  return mapper, disp_w, disp_h
end

local function resolve_pdf_path(filepath)
  if not filepath or filepath == "" then return nil end
  local function readable(p)
    local f = io.open(p, "rb")
    if f then f:close(); return true end
    return false
  end
  if readable(filepath) then return filepath end
  if readable(filepath .. ".pdf") then return filepath .. ".pdf" end
  if kpse and kpse.find_file then
    local found = kpse.find_file(filepath, "graphic/figure")
      or kpse.find_file(filepath .. ".pdf", "graphic/figure")
      or kpse.find_file(filepath)
      or kpse.find_file(filepath .. ".pdf")
    if found then return found end
  end
  return filepath
end

local function scan_content_stream(stream_or_arr, resources, initial_ctm, map_pt, glyphs_out, font_cache, depth)
  if not stream_or_arr or depth > 16 then return end

  local res_fonts = nil
  local res_xobjs = nil
  if resources then
    local okf, rf = pcall(function() return resources.Font end)
    if okf then res_fonts = rf end
    local okx, rx = pcall(function() return resources.XObject end)
    if okx then res_xobjs = rx end
  end

  local function get_font(name)
    if not name then return load_font_info(nil) end
    local cache_key = tostring(resources) .. "::" .. name
    if font_cache[cache_key] then return font_cache[cache_key] end
    local fdict = nil
    if res_fonts then
      local ok, fd = pcall(function() return res_fonts[name] end)
      if ok then fdict = fd end
    end
    local finfo = load_font_info(fdict)
    font_cache[cache_key] = finfo
    return finfo
  end

  local gs_stack = {}
  local ctm = mat_copy(initial_ctm)
  local text_state = {
    font = load_font_info(nil),
    font_size = 10.0,
    tc = 0.0,
    tw = 0.0,
    tz = 100.0,
    tl = 0.0,
    ts = 0.0,
  }
  local tm = mat_id()
  local tlm = mat_id()

  local function show_string(raw)
    if not raw or #raw == 0 then return end
    local finfo = text_state.font
    local tfs = text_state.font_size
    local th = text_state.tz / 100.0
    local trise = text_state.ts
    local tc = text_state.tc
    local tw = text_state.tw

    local decoded = decode_pdf_string(finfo, raw)
    for i = 1, #decoded do
      local g = decoded[i]
      local w0 = g.width / 1000.0
      local adv = (w0 * tfs + tc + ((g.blen == 1 and g.code == 32) and tw or 0.0)) * th

      if g.text ~= "" then
        -- Text rendering matrix: [tfs*th, 0, 0, tfs, 0, trise] * tm * ctm
        local tmat = { tfs * th, 0, 0, tfs, 0, trise }
        local trm = mat_mul(mat_mul(tmat, tm), ctm)

        local asc = finfo.ascent / 1000.0
        local desc = finfo.descent / 1000.0
        local gw = math.max(w0, 0.01)

        local x1, y1 = mat_apply(trm, 0, desc)
        local x2, y2 = mat_apply(trm, gw, desc)
        local x3, y3 = mat_apply(trm, gw, asc)
        local x4, y4 = mat_apply(trm, 0, asc)
        local bx, by = mat_apply(trm, 0, 0)

        local u1, v1 = map_pt(x1, y1)
        local u2, v2 = map_pt(x2, y2)
        local u3, v3 = map_pt(x3, y3)
        local u4, v4 = map_pt(x4, y4)
        local _, vb = map_pt(bx, by)

        local umin = math.min(u1, u2, u3, u4)
        local umax = math.max(u1, u2, u3, u4)
        local vmin = math.min(v1, v2, v3, v4)
        local vmax = math.max(v1, v2, v3, v4)

        glyphs_out[#glyphs_out + 1] = {
          text = g.text,
          u0 = umin,
          v0 = vmin,
          u1 = umax,
          v1 = vmax,
          v_base = vb,
          h_font = math.max(vmax - vmin, 0.004),
        }
      end

      -- Advance text matrix
      tm = mat_mul({ 1, 0, 0, 1, adv, 0 }, tm)
    end
  end

  local operators = {
    q = function()
      gs_stack[#gs_stack + 1] = {
        ctm = mat_copy(ctm),
        font = text_state.font,
        font_size = text_state.font_size,
        tc = text_state.tc,
        tw = text_state.tw,
        tz = text_state.tz,
        tl = text_state.tl,
        ts = text_state.ts,
      }
    end,
    Q = function()
      local top = gs_stack[#gs_stack]
      if top then
        gs_stack[#gs_stack] = nil
        ctm = top.ctm
        text_state.font = top.font
        text_state.font_size = top.font_size
        text_state.tc = top.tc
        text_state.tw = top.tw
        text_state.tz = top.tz
        text_state.tl = top.tl
        text_state.ts = top.ts
      end
    end,
    cm = function(s)
      local f = s:popnumber() or 0
      local e = s:popnumber() or 0
      local d = s:popnumber() or 1
      local c = s:popnumber() or 0
      local b = s:popnumber() or 0
      local a = s:popnumber() or 1
      ctm = mat_mul({ a, b, c, d, e, f }, ctm)
    end,
    BT = function()
      tm = mat_id()
      tlm = mat_id()
    end,
    ET = function()
      -- end text object
    end,
    Tf = function(s)
      local sz = s:popnumber() or 10
      local name = s:popname()
      text_state.font = get_font(name)
      text_state.font_size = sz
    end,
    Tc = function(s) text_state.tc = s:popnumber() or 0 end,
    Tw = function(s) text_state.tw = s:popnumber() or 0 end,
    Tz = function(s) text_state.tz = s:popnumber() or 100 end,
    TL = function(s) text_state.tl = s:popnumber() or 0 end,
    Ts = function(s) text_state.ts = s:popnumber() or 0 end,
    Tm = function(s)
      local f = s:popnumber() or 0
      local e = s:popnumber() or 0
      local d = s:popnumber() or 1
      local c = s:popnumber() or 0
      local b = s:popnumber() or 0
      local a = s:popnumber() or 1
      tm = { a, b, c, d, e, f }
      tlm = mat_copy(tm)
    end,
    Td = function(s)
      local ty = s:popnumber() or 0
      local tx = s:popnumber() or 0
      tlm = mat_mul({ 1, 0, 0, 1, tx, ty }, tlm)
      tm = mat_copy(tlm)
    end,
    TD = function(s)
      local ty = s:popnumber() or 0
      local tx = s:popnumber() or 0
      text_state.tl = -ty
      tlm = mat_mul({ 1, 0, 0, 1, tx, ty }, tlm)
      tm = mat_copy(tlm)
    end,
    ["T*"] = function()
      tlm = mat_mul({ 1, 0, 0, 1, 0, -text_state.tl }, tlm)
      tm = mat_copy(tlm)
    end,
    Tj = function(s)
      local str = s:popstring()
      show_string(str)
    end,
    ["'"] = function(s)
      local str = s:popstring()
      tlm = mat_mul({ 1, 0, 0, 1, 0, -text_state.tl }, tlm)
      tm = mat_copy(tlm)
      show_string(str)
    end,
    ['"'] = function(s)
      local str = s:popstring()
      local ac = s:popnumber() or 0
      local aw = s:popnumber() or 0
      text_state.tw = aw
      text_state.tc = ac
      tlm = mat_mul({ 1, 0, 0, 1, 0, -text_state.tl }, tlm)
      tm = mat_copy(tlm)
      show_string(str)
    end,
    TJ = function(s)
      local arr = s:poparray()
      if not arr then return end
      local tfs = text_state.font_size
      local th = text_state.tz / 100.0
      for i = 1, #arr do
        local entry = arr[i]
        local etype = entry[1]
        local eval = entry[2]
        if etype == "string" then
          show_string(eval)
        elseif etype == "integer" or etype == "real" or etype == "number" then
          local dx = (-eval / 1000.0) * tfs * th
          tm = mat_mul({ 1, 0, 0, 1, dx, 0 }, tm)
        end
      end
    end,
    Do = function(s)
      local xname = s:popname()
      if not xname or not res_xobjs then return end
      local ok, xobj = pcall(function() return res_xobjs[xname] end)
      if not ok or not xobj then return end
      local oks, sub = pcall(function() return xobj.Subtype end)
      if not oks or sub ~= "Form" then return end
      local form_mat = mat_id()
      local okm, fm = pcall(function() return xobj.Matrix end)
      if okm and fm and #fm >= 6 then
        form_mat = { fm[1], fm[2], fm[3], fm[4], fm[5], fm[6] }
      end
      local okr, xres = pcall(function() return xobj.Resources end)
      local sub_ctm = mat_mul(form_mat, ctm)
      scan_content_stream(xobj, (okr and xres) or resources, sub_ctm, map_pt, glyphs_out, font_cache, depth + 1)
    end,
  }

  pcall(pdfscanner.scan, stream_or_arr, operators, {})
end

--------------------------------------------------------------------------------
-- 7. Line Reconstruction & Normalized Character Stream
--------------------------------------------------------------------------------

local function group_glyphs_into_lines(glyphs, geometric_sort, aspect)
  aspect = aspect or 1.414
  local list = glyphs
  if geometric_sort then
    list = {}
    for i = 1, #glyphs do list[i] = glyphs[i] end
    table.sort(list, function(a, b)
      local tol = 0.4 * math.max(a.h_font, b.h_font)
      if math.abs(a.v_base - b.v_base) > tol then
        return a.v_base < b.v_base
      end
      return a.u0 < b.u0
    end)
  end

  local lines = {}
  local cur_line = nil

  for i = 1, #list do
    local g = list[i]
    local start_new = false
    if not cur_line then
      start_new = true
    else
      local prev = cur_line[#cur_line]
      local hmax_v = math.max(g.h_font, prev.h_font)
      local hmax_u = hmax_v * aspect
      local dy = math.abs(g.v_base - prev.v_base)
      local dx = g.u0 - prev.u1
      -- Detect new visual line or column jump
      if dy > 0.55 * hmax_v then
        start_new = true
      elseif g.u0 < prev.u0 - 0.8 * hmax_u then
        start_new = true
      elseif dx > 4.5 * hmax_u then
        start_new = true
      end
    end

    if start_new then
      cur_line = { g }
      lines[#lines + 1] = cur_line
    else
      cur_line[#cur_line + 1] = g
    end
  end

  return lines
end

local function build_searchable_stream(lines, dehyphenate, relaxed, aspect)
  aspect = aspect or 1.414
  -- Produces:
  --   norm_str  : normalized UTF-8 string
  --   byte_to_g : map from 1-based byte offset in norm_str -> { glyph = g, line = line_idx }
  local chunks = {}
  local byte_to_g = {}
  local cur_byte = 1
  local prev_was_space = true
  local prev_was_cjk = false

  local function push_str(s, g, line_idx)
    if s == "" then return end
    chunks[#chunks + 1] = s
    for b = 0, #s - 1 do
      byte_to_g[cur_byte + b] = { glyph = g, line = line_idx }
    end
    cur_byte = cur_byte + #s
  end

  local function pop_last_byte()
    if #chunks == 0 then return end
    local last = chunks[#chunks]
    if #last == 1 then
      chunks[#chunks] = nil
      cur_byte = cur_byte - 1
      byte_to_g[cur_byte] = nil
    else
      chunks[#chunks] = last:sub(1, #last - 1)
      cur_byte = cur_byte - 1
      byte_to_g[cur_byte] = nil
    end
  end

  for li = 1, #lines do
    local line = lines[li]

    -- Line boundary handling between line li-1 and line li
    if li > 1 and #chunks > 0 then
      local first_g = line[1]
      local first_cp = nil
      for _, cp in utf8.codes(first_g.text) do
        first_cp = cp
        break
      end
      local joined_hyphen = false
      if dehyphenate and not prev_was_space and #chunks > 0 then
        local tail = chunks[#chunks]
        if tail:sub(-1) == "-" and first_cp and is_latin_letter_cp(first_cp) then
          pop_last_byte()
          joined_hyphen = true
        end
      end
      if not joined_hyphen and not prev_was_space then
        local cur_cjk = first_cp and is_cjk_cp(first_cp) or false
        if not (prev_was_cjk or cur_cjk) then
          push_str(" ", line[1], li)
          prev_was_space = true
        end
      end
    end

    for gi = 1, #line do
      local g = line[gi]
      -- Synthetic space detection from horizontal gap between adjacent glyphs on the same line
      if gi > 1 and not prev_was_space then
        local prev_g = line[gi - 1]
        local href_u = math.max(g.h_font, prev_g.h_font) * aspect
        local gap = g.u0 - prev_g.u1
        local first_cp = nil
        for _, cp in utf8.codes(g.text) do
          first_cp = cp
          break
        end
        local cur_cjk = first_cp and is_cjk_cp(first_cp) or false
        local thresh = (prev_was_cjk or cur_cjk) and (0.45 * href_u) or (0.14 * href_u)
        if gap > thresh and not (prev_was_cjk and cur_cjk) then
          push_str(" ", g, li)
          prev_was_space = true
        end
      end

      for _, cp in utf8.codes(g.text) do
        local s = normalize_cp_to_str(cp, relaxed)
        if s == " " then
          if not prev_was_space and not prev_was_cjk then
            push_str(" ", g, li)
            prev_was_space = true
          end
        elseif s ~= "" then
          local cur_cjk = is_cjk_cp(cp)
          if cur_cjk and prev_was_space and #chunks > 0 and chunks[#chunks]:sub(-1) == " " then
            pop_last_byte()
          end
          push_str(s, g, li)
          prev_was_space = false
          prev_was_cjk = cur_cjk
        end
      end
    end
  end

  return table.concat(chunks), byte_to_g
end

local function load_page_data(filepath, pagenum)
  local rpath = resolve_pdf_path(filepath)
  if not rpath then return nil, "Empty PDF path" end

  page_cache[rpath] = page_cache[rpath] or {}
  if page_cache[rpath][pagenum] then
    return page_cache[rpath][pagenum]
  end

  local doc = pdfe.open(rpath)
  if not doc then
    return nil, "Cannot open PDF file: " .. tostring(rpath)
  end
  local npages = pdfe.getnofpages(doc)
  if pagenum < 1 or pagenum > npages then
    pdfe.close(doc)
    return nil, string.format("Page %d out of range (1..%d)", pagenum, npages)
  end

  local page = pdfe.getpage(doc, pagenum)
  local crop = get_inherited_box(page, "CropBox") or get_inherited_box(page, "MediaBox")
  if not crop then
    pdfe.close(doc)
    return nil, "Page has no MediaBox/CropBox"
  end
  local rotate = get_inherited_field(page, "Rotate") or 0
  local resources = get_inherited_field(page, "Resources")
  local map_pt, disp_w, disp_h = make_page_coord_mapper(crop, rotate)
  local aspect = disp_h / disp_w

  local glyphs = {}
  local font_cache = {}
  local okc, contents = pcall(function() return page.Contents end)
  if okc and contents then
    scan_content_stream(contents, resources, mat_id(), map_pt, glyphs, font_cache, 0)
  end

  pdfe.close(doc)

  local lines_stream = group_glyphs_into_lines(glyphs, false, aspect)
  local lines_geom = group_glyphs_into_lines(glyphs, true, aspect)

  local pdata = {
    glyphs = glyphs,
    views = {},
  }

  local function add_view(lines, dehyph, relaxed)
    local s, bmap = build_searchable_stream(lines, dehyph, relaxed, aspect)
    pdata.views[#pdata.views + 1] = {
      str = s,
      str_lc = lowercase_ascii_utf8(s),
      bmap = bmap,
      relaxed = relaxed,
    }
  end

  add_view(lines_stream, true, false)
  add_view(lines_stream, false, false)
  add_view(lines_stream, true, true)
  add_view(lines_geom, true, true)

  page_cache[rpath][pagenum] = pdata
  return pdata
end

--------------------------------------------------------------------------------
-- 8. Sentence Match & Bounding Box Merging
--------------------------------------------------------------------------------

local function rects_from_match(bmap, s_byte, e_byte)
  local by_line = {}
  local line_order = {}
  for b = s_byte, e_byte do
    local entry = bmap[b]
    if entry and entry.glyph then
      local li = entry.line
      local g = entry.glyph
      local box = by_line[li]
      if not box then
        box = { u0 = g.u0, v0 = g.v0, u1 = g.u1, v1 = g.v1 }
        by_line[li] = box
        line_order[#line_order + 1] = li
      else
        if g.u0 < box.u0 then box.u0 = g.u0 end
        if g.v0 < box.v0 then box.v0 = g.v0 end
        if g.u1 > box.u1 then box.u1 = g.u1 end
        if g.v1 > box.v1 then box.v1 = g.v1 end
      end
    end
  end
  local rects = {}
  for i = 1, #line_order do
    local b = by_line[line_order[i]]
    -- Clamp to [0, 1]
    b.u0 = math.max(0, math.min(1, b.u0))
    b.u1 = math.max(0, math.min(1, b.u1))
    b.v0 = math.max(0, math.min(1, b.v0))
    b.v1 = math.max(0, math.min(1, b.v1))
    rects[#rects + 1] = b
  end
  return rects
end

-- Find all occurrences of `query` on page `pagenum` of `filepath`.
-- Returns a list of matches; each match is a list of line rects `{u0, v0, u1, v1}`.
function M.find_text(filepath, pagenum, query, opts)
  opts = opts or {}
  local ignore_case = opts.ignore_case or false
  local occurrence = opts.occurrence or 1 -- integer or "all"

  local pdata, err = load_page_data(filepath, pagenum)
  if not pdata then
    return nil, err
  end

  local matches = {}
  for _, view in ipairs(pdata.views) do
    local nq = normalize_query(query, ignore_case, view.relaxed)
    if #nq == 0 then
      return nil, "Empty search query"
    end
    local hay = ignore_case and view.str_lc or view.str
    local pos = 1
    while true do
      local s_b, e_b = string.find(hay, nq, pos, true)
      if not s_b then break end
      local rects = rects_from_match(view.bmap, s_b, e_b)
      if #rects > 0 then
        matches[#matches + 1] = rects
      end
      pos = e_b + 1
    end
    if #matches > 0 then break end
  end

  -- Fallback: if case-sensitive failed, retry case-insensitive ONLY if opts.fallback_ci
  if #matches == 0 and not ignore_case and opts.fallback_ci then
    return M.find_text(filepath, pagenum, query, {
      ignore_case = true,
      occurrence = occurrence,
      fallback_ci = false,
    })
  end

  if #matches == 0 then
    return {}, nil
  end

  if occurrence == "all" then
    return matches, nil
  else
    local idx = tonumber(occurrence) or 1
    if idx < 1 then idx = 1 end
    if idx <= #matches then
      return { matches[idx] }, nil
    else
      return {}, string.format("Occurrence %d requested, but only %d found", idx, #matches)
    end
  end
end

--------------------------------------------------------------------------------
-- 9. PDF Metadata helpers & TeX Bridge Functions
--------------------------------------------------------------------------------

function M.get_num_pages(filepath)
  local rpath = resolve_pdf_path(filepath)
  if not rpath then return 0 end
  if doc_meta_cache[rpath] then
    return doc_meta_cache[rpath].npages
  end
  local doc = pdfe.open(rpath)
  if not doc then return 0 end
  local n = pdfe.getnofpages(doc) or 0
  pdfe.close(doc)
  doc_meta_cache[rpath] = { npages = n }
  return n
end

function M.tex_get_num_pages(filepath)
  local n = M.get_num_pages(filepath)
  tex.sprint("\\annotexLuaSetNumPages{" .. tostring(n) .. "}")
end

-- Bridge invoked from annotex.sty:
-- Resolves a sentence on (filepath, pagenum) and passes the resulting
-- rectangles and anchor coordinates back via catcode-safe alphabetic macros.
function M.tex_find_text(filepath, pagenum, query, occurrence, ignore_case, marker_pos, quote_align)
  local occ = occurrence
  if occ ~= "all" then occ = tonumber(occ) or 1 end
  local ic = (ignore_case == "true" or ignore_case == true)

  local matches, err = M.find_text(filepath, tonumber(pagenum), query, {
    occurrence = occ,
    ignore_case = ic,
  })

  if not matches or #matches == 0 then
    tex.sprint("\\annotexLuaSetSearch{0}{}{0.5}{0.5}{0.5}")
    return
  end

  local rect_tokens = {}
  for mi = 1, #matches do
    local m = matches[mi]
    for ri = 1, #m do
      local r = m[ri]
      rect_tokens[#rect_tokens + 1] = string.format(
        "\\annotexLuaHlRect{%.6f}{%.6f}{%.6f}{%.6f}",
        r.u0, r.v0, r.u1, r.v1
      )
    end
  end

  -- Anchor based on first match
  local m1 = matches[1]
  local first_r = m1[1]
  local last_r = m1[#m1]

  local anchor_u, anchor_v
  if marker_pos == "start" then
    anchor_u = first_r.u0
    anchor_v = 0.5 * (first_r.v0 + first_r.v1)
  elseif marker_pos == "top-start" then
    anchor_u = first_r.u0
    anchor_v = first_r.v0
  elseif marker_pos == "top-end" then
    anchor_u = last_r.u1
    anchor_v = last_r.v0
  elseif marker_pos == "left" then
    anchor_u = first_r.u0
    anchor_v = 0.5 * (first_r.v0 + first_r.v1)
  elseif marker_pos == "right" then
    anchor_u = last_r.u1
    anchor_v = 0.5 * (last_r.v0 + last_r.v1)
  else -- default "end"
    anchor_u = last_r.u1
    anchor_v = 0.5 * (last_r.v0 + last_r.v1)
  end

  local note_v
  if quote_align == "center" then
    note_v = 0.5 * (first_r.v0 + last_r.v1)
  elseif quote_align == "last" then
    note_v = last_r.v0
  else -- default "first"
    note_v = first_r.v0
  end

  tex.sprint(string.format(
    "\\annotexLuaSetSearch{1}{%s}{%.6f}{%.6f}{%.6f}",
    table.concat(rect_tokens),
    anchor_u,
    anchor_v,
    note_v
  ))
end

-- Diagnostic helper: dump reconstructed text of a page to the TeX log
function M.log_page_text(filepath, pagenum)
  local pdata, err = load_page_data(filepath, tonumber(pagenum))
  if not pdata then
    texio.write_nl("log", "[annotex] dump error: " .. tostring(err))
    return
  end
  texio.write_nl("log", string.format("[annotex] === Extracted text for %s page %d ===", tostring(filepath), tonumber(pagenum)))
  texio.write_nl("log", pdata.views[1].str)
  texio.write_nl("log", "[annotex] === End extracted text ===")
end

-- Diagnostic helper: dump reconstructed text of a page (useful for debugging)
function M.dump_page_text(filepath, pagenum)
  local pdata, err = load_page_data(filepath, pagenum)
  if not pdata then return nil, err end
  return pdata.views[1].str
end

return M
