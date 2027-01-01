// CRCGI Compute Offload: manifest reader, checker and resolver (format in ManifestLoader.hpp).
#include "ManifestLoader.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <fstream>
#include <iomanip>
#include <locale>
#include <set>
#include <sstream>

namespace crcgi
{
	namespace
	{
		struct Section
		{
			std::string name;
			int line = 0;
			std::vector<std::pair<std::string, std::string>> items;
			std::vector<int> lines;
		};

		bool read_ini(const std::filesystem::path &path, std::vector<Section> &out, std::string &error, bool preset = false)
		{
			std::ifstream f(path, std::ios::binary);
			if (!f)
			{
				error = "cannot open " + utf8(path);
				return false;
			}
			std::string line;
			int n = 0;
			while (std::getline(f, line))
			{
				++n;
				if (n == 1 && line.size() >= 3 && static_cast<unsigned char>(line[0]) == 0xEF)
					line = line.substr(3);                  // UTF-8 byte order mark
				const size_t comment = line.find(';');
				std::string s = trim(comment == std::string::npos ? line : line.substr(0, comment));
				if (s.empty())
					continue;
				if (s.front() == '[')
				{
					if (s.back() != ']')
					{
						error = utf8(path.filename()) + "(" + std::to_string(n) + "): section header without ']'";
						return false;
					}
					out.push_back({ trim(std::string_view(s).substr(1, s.size() - 2)), n, {}, {} });
					continue;
				}
				const size_t eq = s.find('=');
				if (preset && (eq == std::string::npos || out.empty()))
					continue;
				if (eq == std::string::npos || out.empty())
				{
					error = utf8(path.filename()) + "(" + std::to_string(n) + "): expected 'key = value' inside a section";
					return false;
				}
				out.back().items.emplace_back(trim(std::string_view(s).substr(0, eq)), trim(std::string_view(s).substr(eq + 1)));
				out.back().lines.push_back(n);
			}
			return true;
		}

		std::vector<std::string> split_list(const std::string &s)
		{
			std::vector<std::string> out;
			std::stringstream ss(s);
			std::string item;
			while (std::getline(ss, item, ','))
			{
				item = trim(item);
				if (!item.empty())
					out.push_back(item);
			}
			return out;
		}

		bool parse_type(const std::string &type, char &base, uint32_t &components)
		{
			struct { const char *name; char base; } bases[] = { { "bool", 'b' }, { "int", 'i' }, { "uint", 'u' }, { "float", 'f' } };
			for (const auto &b : bases)
			{
				const std::string n(b.name);
				if (type.compare(0, n.size(), n) != 0)
					continue;
				const std::string rest = type.substr(n.size());
				if (rest.empty())
					components = 1;
				else if (rest.size() == 1 && rest[0] >= '2' && rest[0] <= '4')
					components = static_cast<uint32_t>(rest[0] - '0');
				else
					continue;
				base = b.base;
				return true;
			}
			return false;
		}

		bool references_any(const std::string &expr, const std::set<std::string, std::less<>> &names)
		{
			bool found = false;
			for_each_identifier(expr, [&](std::string_view id) { if (names.find(id) != names.end()) found = true; });
			return found;
		}
	}

	bool layout_constants(const std::vector<ManifestUniform> &uniforms, ConstantLayout &out, std::string &error)
	{
		out = {};
		uint32_t offset = 0;
		for (const ManifestUniform &u : uniforms)
		{
			ConstantField f;
			f.name = u.name;
			if (!parse_type(u.type, f.base, f.components))
			{
				error = "[ConstantBuffer] " + u.name + ": unsupported type '" + u.type + "'";
				return false;
			}
			const uint32_t size = 4 * f.components;
			if ((offset % 16) + size > 16)
				offset = align_up(offset, 16);
			f.offset = offset;
			offset += size;
			out.fields.push_back(f);
		}
		out.size = std::max(16u, align_up(offset, 16));
		return true;
	}

	bool build_in_settings(const std::string &source, const ConstantLayout &layout, const std::vector<uint8_t> &settings, std::string &out, std::string &error)
	{
		const size_t begin = source.find("cbuffer CRCGI_Settings");
		const size_t end = begin == std::string::npos ? begin : source.find("};", begin);
		if (end == std::string::npos || settings.size() < layout.size)
		{
			error = "the kernel source has no settings buffer to replace";
			return false;
		}
		std::string text;
		for (const ConstantField &f : layout.fields)
		{
			const std::string type = std::string(f.base == 'b' ? "bool" : f.base == 'i' ? "int" : f.base == 'u' ? "uint" : "float") +
				(f.components > 1 ? std::to_string(f.components) : std::string());
			std::string values;
			for (uint32_t c = 0; c < f.components; ++c)
			{
				const uint8_t *at = settings.data() + f.offset + 4 * c;
				if (c != 0)
					values += ", ";
				if (f.base == 'f')
				{
					float v = 0.0f;
					std::memcpy(&v, at, 4);
					if (!std::isfinite(v))
					{
						error = f.name + " is not a finite number";
						return false;
					}
					// Nine digits give back exactly this float; the C locale's point whatever the game set.
					std::ostringstream number;
					number.imbue(std::locale::classic());
					number << std::scientific << std::setprecision(8) << v;
					values += number.str();
				}
				else
				{
					int32_t v = 0;
					std::memcpy(&v, at, 4);
					values += f.base == 'b' ? (v != 0 ? "true" : "false") : f.base == 'u' ? std::to_string(static_cast<uint32_t>(v)) + "u" :
						v == INT32_MIN ? std::string("(-2147483647 - 1)") : std::to_string(v);
				}
			}
			text += "static const " + type + " " + f.name + " = " + (f.components > 1 ? type + "(" + values + ")" : values) + ";\n";
		}
		out = source.substr(0, begin) + text + source.substr(end + 2);
		return true;
	}

	bool pack_preset_constants(const std::filesystem::path &preset, const Manifest &manifest,
		const ConstantLayout &layout, std::vector<uint8_t> &settings, std::string &error)
	{
		UniformDefaults values = manifest.uniform_defaults;
		std::vector<Section> sections;
		std::error_code ec;
		if (std::filesystem::exists(preset, ec) && !read_ini(preset, sections, error, true))
			return false;
		for (const Section &section : sections)
			if (section.name == manifest.target_fx)
				for (const auto &[key, value] : section.items)
					values[key] = value;

		for (const ConstantField &field : layout.fields)
		{
			const auto value = values.find(field.name);
			const auto parts = value != values.end() ? split_list(value->second) : std::vector<std::string>{};
			if (parts.size() != field.components)
			{
				error = "missing or incomplete preset value for '" + field.name + "'";
				return false;
			}
			for (uint32_t c = 0; c < field.components; ++c)
			{
				ExprValue parsed;
				if (!parse_number(parts[c], parsed) || !std::isfinite(parsed.as_double()))
				{
					error = "invalid preset value for '" + field.name + "'";
					return false;
				}
				uint8_t *dst = settings.data() + field.offset + c * 4;
				const double n = parsed.as_double();
				if (field.base == 'f')
				{
					const float v = static_cast<float>(n);
					std::memcpy(dst, &v, sizeof(v));
				}
				else if (field.base == 'i')
				{
					const int32_t v = static_cast<int32_t>(std::clamp(n, double(INT32_MIN), double(INT32_MAX)));
					std::memcpy(dst, &v, sizeof(v));
				}
				else
				{
					const uint32_t v = field.base == 'b' ? uint32_t(n != 0.0) :
						static_cast<uint32_t>(std::clamp(n, 0.0, double(UINT32_MAX)));
					std::memcpy(dst, &v, sizeof(v));
				}
			}
		}
		return true;
	}


	bool load_manifest(const std::filesystem::path &path, Manifest &m, std::string &error)
	{
		m = {};
		m.path = path;
		std::vector<Section> sections;
		if (!read_ini(path, sections, error))
			return false;
		const std::string file = utf8(path.filename());
		auto fail = [&](const Section &s, size_t item, const std::string &msg) {
			const int line = item < s.lines.size() ? s.lines[item] : s.line;
			error = file + "(" + std::to_string(line) + ") [" + s.name + "]: " + msg;
			return false;
		};

		for (const Section &s : sections)
		{
			if (s.name == "Shader")
			{
				for (size_t i = 0; i < s.items.size(); ++i)
				{
					const auto &[k, v] = s.items[i];
					if (k == "TargetFX") m.target_fx = v;
					else if (k == "Technique") m.technique = v;
					else if (k == "ComputeFile") m.compute_file = v;
					else if (k == "EnableMacro") m.enable_macro = v;
					else if (k == "Version") m.version = v;
					else return fail(s, i, "unknown key '" + k + "'");
				}
			}
			else if (s.name == "Preprocessor")
				m.preprocessor.insert(m.preprocessor.end(), s.items.begin(), s.items.end());
			else if (s.name == "Derived")
				m.derived.insert(m.derived.end(), s.items.begin(), s.items.end());
			else if (s.name == "UniformDefaults")
			{
				for (const auto &[k, v] : s.items)
					m.uniform_defaults[k] = v;
			}
			else if (s.name == "ConstantBuffer")
			{
				for (const auto &[k, v] : s.items)
					m.constants.push_back({ k, v });
			}
			else if (s.name.compare(0, 8, "Texture.") == 0)
			{
				ManifestTexture t;
				t.name = s.name.substr(8);
				bool have_reg = false;
				for (size_t i = 0; i < s.items.size(); ++i)
				{
					const auto &[k, v] = s.items[i];
					if (k == "Register")
					{
						ExprValue r;
						if (!parse_number(v, r) || !r.is_int || r.i < kFirstManifestRegister || r.i >= kMaxShaderResources)
							return fail(s, i, "Register must be an integer from " + std::to_string(kFirstManifestRegister) + " to " +
								std::to_string(kMaxShaderResources - 1));
						t.reg = static_cast<uint32_t>(r.i);
						have_reg = true;
					}
					else if (k == "Width") t.width = v;
					else if (k == "Height") t.height = v;
					else if (k == "Format") t.format = v;
					else if (k == "MipLevels") t.mip_levels = v;
					else if (k == "Condition") t.condition = v;
					else if (k == "Semantic") t.semantic = v;
					else if (k == "HistoryOf") t.history_of = v;
					else return fail(s, i, "unknown key '" + k + "'");
				}
				if (!have_reg)
					return fail(s, s.items.size(), "Register is required");
				m.textures.push_back(std::move(t));
			}
			else if (s.name.compare(0, 5, "Pass.") == 0)
			{
				ManifestPass p;
				p.name = s.name.substr(5);
				for (size_t i = 0; i < s.items.size(); ++i)
				{
					const auto &[k, v] = s.items[i];
					if (k == "Kernel") p.kernel = v;
					else if (k == "DispatchX") p.dispatch[0] = v;
					else if (k == "DispatchY") p.dispatch[1] = v;
					else if (k == "DispatchZ") p.dispatch[2] = v;
					else if (k == "SRVs")
					{
						p.srvs_all = v == "*";
						if (!p.srvs_all && v != "-")         // '-': none of the manifest's textures
							p.srvs = split_list(v);
					}
					else if (k.size() == 4 && k.compare(0, 3, "UAV") == 0 && k[3] >= '0' && k[3] < '0' + static_cast<char>(kMaxOutputs))
					{
						const size_t idx = static_cast<size_t>(k[3] - '0');
						if (p.uavs.size() <= idx)
							p.uavs.resize(idx + 1);
						p.uavs[idx].texture = v;
					}
					else if (k.size() == 14 && k.compare(0, 3, "UAV") == 0 && k.compare(4, 10, ".Condition") == 0)
					{
						const size_t idx = static_cast<size_t>(k[3] - '0');
						if (idx >= kMaxOutputs)
							return fail(s, i, "output index out of range");
						if (p.uavs.size() <= idx)
							p.uavs.resize(idx + 1);
						p.uavs[idx].condition = v;
					}
					else if (k == "Condition") p.conditions.push_back(v);
					else if (k == "Async") {}                 // accepted and ignored: every pass runs on the game's queue
					else if (k == "IndirectBuffer")
						return fail(s, i, "IndirectBuffer is not supported by this version of the add-on");
					else return fail(s, i, "unknown key '" + k + "'");
				}
				if (p.kernel.empty())
					return fail(s, s.items.size(), "Kernel is required");
				if (p.uavs.empty())
					return fail(s, s.items.size(), "a pass needs at least UAV0");
				for (size_t u = 0; u < p.uavs.size(); ++u)
					if (p.uavs[u].texture.empty())
						return fail(s, s.items.size(), "UAV" + std::to_string(u) + " is missing (outputs are numbered without gaps)");
				m.passes.push_back(std::move(p));
			}
			else
				return fail(s, 0, "unknown section");
		}

		auto shader_fail = [&](const std::string &msg) { error = file + " [Shader]: " + msg; return false; };
		if (m.target_fx.empty()) return shader_fail("TargetFX is required");
		if (m.compute_file.empty()) return shader_fail("ComputeFile is required");
		if (m.enable_macro.empty()) return shader_fail("EnableMacro is required");
		if (m.passes.empty())
		{
			error = file + ": no [Pass.*] sections";
			return false;
		}

		// Names, registers and references.
		std::set<std::string> names;
		std::set<uint32_t> regs;
		std::set<std::string> semantics;
		for (const ManifestTexture &t : m.textures)
		{
			if (!names.insert(t.name).second) { error = file + " [Texture." + t.name + "]: declared twice"; return false; }
			if (!regs.insert(t.reg).second) { error = file + " [Texture." + t.name + "]: Register " + std::to_string(t.reg) + " is used twice"; return false; }
			if (!t.semantic.empty() && !semantics.insert(t.semantic).second) { error = file + " [Texture." + t.name + "]: Semantic " + t.semantic + " is used twice"; return false; }
			if (!find_format(t.format))
			{
				// a conditional format is an expression; checked when it is resolved
				if (t.format.find('?') == std::string::npos) { error = file + " [Texture." + t.name + "]: unknown Format '" + t.format + "'"; return false; }
			}
		}
		for (const ManifestTexture &t : m.textures)
		{
			if (!t.history_of.empty())
			{
				const auto other = std::find_if(m.textures.begin(), m.textures.end(), [&](const ManifestTexture &o) { return o.name == t.history_of; });
				if (other == m.textures.end()) { error = file + " [Texture." + t.name + "]: HistoryOf names an unknown texture"; return false; }
				if (!other->history_of.empty()) { error = file + " [Texture." + t.name + "]: HistoryOf must name the current-frame texture"; return false; }
			}
		}
		for (const ManifestPass &p : m.passes)
		{
			for (const ManifestOutput &o : p.uavs)
				if (!names.count(o.texture)) { error = file + " [Pass." + p.name + "]: unknown output texture " + o.texture; return false; }
			for (const std::string &s : p.srvs)
				if (!names.count(s)) { error = file + " [Pass." + p.name + "]: unknown shader resource " + s; return false; }
			for (const ManifestOutput &o : p.uavs)
			{
				const auto t = std::find_if(m.textures.begin(), m.textures.end(), [&](const ManifestTexture &x) { return x.name == o.texture; });
				if (!t->history_of.empty()) { error = file + " [Pass." + p.name + "]: " + o.texture + " is a previous-frame texture and cannot be written"; return false; }
			}
		}
		ConstantLayout layout;
		if (!layout_constants(m.constants, layout, error))
		{
			error = file + " " + error;
			return false;
		}
		return true;
	}

	bool resolve_manifest(const Manifest &m, const std::string &compute_source, uint32_t width, uint32_t height,
		const DefinitionLookup &definition, ResolvedManifest &r, std::string &error)
	{
		r = {};
		r.width = width;
		r.height = height;
		const std::string file = utf8(m.path.filename());
		std::set<std::string, std::less<>> uniform_names;
		for (const ManifestUniform &u : m.constants)
			uniform_names.insert(u.name);

		auto lookup = [&r](std::string_view name, ExprValue &v) {
			const auto it = r.macros.find(name);
			if (it == r.macros.end())
				return false;
			v = it->second;
			return true;
		};
		auto eval = [&](const std::string &where, const std::string &expr, ExprValue &v) {
			std::string e;
			if (!evaluate(expr, lookup, v, e))
			{
				error = file + " " + where + ": " + e + " in '" + expr + "'";
				return false;
			}
			return true;
		};

		r.macros["BUFFER_WIDTH"] = ExprValue::from_int(width);
		r.macros["BUFFER_HEIGHT"] = ExprValue::from_int(height);
		r.defines.emplace_back("BUFFER_WIDTH", std::to_string(width));
		r.defines.emplace_back("BUFFER_HEIGHT", std::to_string(height));
		r.defines.emplace_back("BUFFER_RCP_WIDTH", "(1.0 / BUFFER_WIDTH)");
		r.defines.emplace_back("BUFFER_RCP_HEIGHT", "(1.0 / BUFFER_HEIGHT)");
		for (const auto &[name, def] : m.preprocessor)
		{
			std::string value;
			if (!definition(name, value) || trim(value).empty())
				value = def;
			value = trim(value);
			ExprValue v;
			if (!parse_number(value, v))
			{
				error = file + " [Preprocessor] " + name + ": '" + value + "' is not a number";
				return false;
			}
			r.macros[name] = v;
			r.defines.emplace_back(name, value);
		}
		for (const auto &[name, expr] : m.derived)
		{
			ExprValue v;
			if (!eval("[Derived] " + name, expr, v))
				return false;
			r.macros[name] = v;
		}

		// Textures.
		r.textures.resize(m.textures.size());
		for (size_t i = 0; i < m.textures.size(); ++i)
		{
			const ManifestTexture &t = m.textures[i];
			ResolvedTexture &rt = r.textures[i];
			rt.src = &t;
			const std::string where = "[Texture." + t.name + "]";
			ExprValue v;
			if (!t.condition.empty())
			{
				if (!eval(where + " Condition", t.condition, v))
					return false;
				rt.exists = v.truthy();
			}
			if (!rt.exists)
				continue;
			ExprValue w, h, l;
			if (!eval(where + " Width", t.width, w) || !eval(where + " Height", t.height, h) || !eval(where + " MipLevels", t.mip_levels, l))
				return false;
			if (w.i < 1 || h.i < 1 || w.i > 16384 || h.i > 16384)
			{
				error = file + " " + where + ": size " + std::to_string(w.i) + " x " + std::to_string(h.i) + " is out of range";
				return false;
			}
			rt.width = static_cast<uint32_t>(w.i);
			rt.height = static_cast<uint32_t>(h.i);
			uint32_t max_levels = 1;
			for (uint32_t s = std::max(rt.width, rt.height); s > 1; s >>= 1)
				++max_levels;
			rt.levels = static_cast<uint32_t>(std::clamp<int64_t>(l.i, 1, max_levels));
			std::string fmt = t.format;
			if (!find_format(fmt))
			{
				error = file + " " + where + ": unknown Format '" + fmt + "'";
				return false;
			}
			rt.format = find_format(fmt)->format;
		}
		for (size_t i = 0; i < m.textures.size(); ++i)
		{
			if (m.textures[i].history_of.empty() || !r.textures[i].exists)
				continue;
			for (size_t j = 0; j < m.textures.size(); ++j)
			{
				if (m.textures[j].name != m.textures[i].history_of)
					continue;
				ResolvedTexture &a = r.textures[i], &b = r.textures[j];
				if (!b.exists || a.width != b.width || a.height != b.height || a.format != b.format)
				{
					error = file + " [Texture." + m.textures[i].name + "]: a history texture must exist with its current-frame texture and match its size and format";
					return false;
				}
				a.levels = b.levels = std::max(a.levels, b.levels);
				a.is_history = true;
				a.history_partner = static_cast<int>(j);
				b.history_partner = static_cast<int>(i);
			}
		}

		// Passes.
		r.passes.resize(m.passes.size());
		for (size_t pi = 0; pi < m.passes.size(); ++pi)
		{
			const ManifestPass &p = m.passes[pi];
			ResolvedPass &rp = r.passes[pi];
			rp.src = &p;
			const std::string where = "[Pass." + p.name + "]";
			for (const std::string &c : p.conditions)
			{
				if (references_any(c, uniform_names))
				{
					// Checked now, not when a frame evaluates it: a name that is neither a macro nor a setting would make the condition
					// fail every frame, and the pass would silently never run.
					std::string unknown;
					for_each_identifier(c, [&](std::string_view id) {
						if (unknown.empty() && uniform_names.find(id) == uniform_names.end() && r.macros.find(id) == r.macros.end())
							unknown = std::string(id);
					});
					if (!unknown.empty())
					{
						error = file + " " + where + " Condition: '" + unknown + "' is neither a [Preprocessor] or [Derived] name nor a "
							"[ConstantBuffer] setting";
						return false;
					}
					rp.runtime_conditions.push_back(c);
					continue;
				}
				ExprValue v;
				if (!eval(where + " Condition", c, v))
					return false;
				rp.exists = rp.exists && v.truthy();
			}
			if (!rp.exists)
				continue;
			for (int a = 0; a < 3; ++a)
			{
				ExprValue v;
				if (!eval(where + " Dispatch", p.dispatch[a], v))
					return false;
				if (v.i < 1 || v.i > 65535)
				{
					error = file + " " + where + ": thread-group count " + std::to_string(v.i) + " is out of range";
					return false;
				}
				rp.groups[a] = static_cast<uint32_t>(v.i);
			}
			for (size_t u = 0; u < p.uavs.size(); ++u)
			{
				if (!p.uavs[u].condition.empty())
				{
					ExprValue v;
					if (!eval(where + " UAV" + std::to_string(u) + ".Condition", p.uavs[u].condition, v))
						return false;
					if (!v.truthy())
						break;                          // conditional outputs are the last ones
				}
				const auto it = std::find_if(m.textures.begin(), m.textures.end(), [&](const ManifestTexture &t) { return t.name == p.uavs[u].texture; });
				const int ti = static_cast<int>(it - m.textures.begin());
				if (!r.textures[ti].exists)
				{
					error = file + " " + where + ": output " + p.uavs[u].texture + " does not exist with these settings";
					return false;
				}
				rp.outputs.push_back(ti);
			}
			rp.reads.assign(m.textures.size(), false);
			for (size_t ti = 0; ti < m.textures.size(); ++ti)
			{
				if (!r.textures[ti].exists)
					continue;
				const bool listed = p.srvs_all || std::find(p.srvs.begin(), p.srvs.end(), m.textures[ti].name) != p.srvs.end();
				const bool written = std::find(rp.outputs.begin(), rp.outputs.end(), static_cast<int>(ti)) != rp.outputs.end();
				rp.reads[ti] = listed && !written;
			}
		}

		if (!layout_constants(m.constants, r.constants, error))
			return false;

		uint64_t key = fnv1a64_str(compute_source);
		for (const auto &[n, v] : r.defines)
		{
			key = fnv1a64_str(n, key);
			key = fnv1a64_str("=", key);
			key = fnv1a64_str(v, key);
		}
		r.compile_key = key;
		return true;
	}

	bool pass_enabled(const ResolvedManifest &r, const ResolvedPass &p, const std::function<bool(std::string_view, ExprValue &)> &uniform)
	{
		if (!p.exists)
			return false;
		for (const std::string &c : p.runtime_conditions)
		{
			ExprValue v;
			std::string e;
			const bool ok = evaluate(c, [&](std::string_view name, ExprValue &out) {
				const auto it = r.macros.find(name);
				if (it != r.macros.end())
				{
					out = it->second;
					return true;
				}
				return uniform(name, out);
			}, v, e);
			if (!ok || !v.truthy())
				return false;
		}
		return true;
	}

	std::vector<std::filesystem::path> find_manifests(const std::vector<std::filesystem::path> &folders)
	{
		std::vector<std::filesystem::path> out;
		for (const auto &folder : folders)
		{
			std::error_code ec;
			if (!std::filesystem::is_directory(folder, ec))
				continue;
			for (const auto &e : std::filesystem::directory_iterator(folder, ec))
			{
				const std::string n = utf8(e.path().filename());
				if (e.is_regular_file(ec) && n.size() > 12 && n.compare(n.size() - 12, 12, ".compute.ini") == 0)
					out.push_back(e.path());
			}
		}
		std::sort(out.begin(), out.end());
		return out;
	}
}
