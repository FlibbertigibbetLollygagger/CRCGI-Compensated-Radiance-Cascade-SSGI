// Unit tests of the add-on's portable modules: the expression evaluator, the constant buffer packing, the manifest checks and the UI
// profile files. Builds and runs on any OS (Docs/tooling.md).
#include "../addon/Core/ApiTranslation.hpp"
#include "../addon/Core/ExprEval.hpp"
#include "../addon/Manifest/ManifestLoader.hpp"
#include "../addon/UIExclusion/ProfileStorage.hpp"

#include "../addon/Core/DepthAnalysis.hpp"
#include "../addon/Core/DepthSample.hpp"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <map>
#include <iterator>
#include <limits>

using namespace crcgi;

static int g_failed = 0, g_passed = 0;
static void check(bool ok, const char *what)
{
	(ok ? g_passed : g_failed)++;
	std::printf("%s  %s\n", ok ? "pass" : "FAIL", what);
}

static bool eval(const char *expr, std::map<std::string, ExprValue> vars, ExprValue &out, std::string &err)
{
	return evaluate(expr, [&](std::string_view n, ExprValue &v) {
		const auto it = vars.find(std::string(n));
		if (it == vars.end())
			return false;
		v = it->second;
		return true;
	}, out, err);
}

static void write(const std::filesystem::path &p, const std::string &text)
{
	std::ofstream(p, std::ios::binary) << text;
}

static std::string read(const std::filesystem::path &p)
{
	std::ifstream f(p, std::ios::binary);
	return std::string(std::istreambuf_iterator<char>(f), {});
}

int main(int argc, char **argv)
{
	const auto I = ExprValue::from_int;
	ExprValue v;
	std::string err;

	// ---- expressions
	check(eval("1920 / 4", {}, v, err) && v.is_int && v.i == 480, "integer division stays integer (1920 / 4 = 480)");
	check(eval("7 / 2", {}, v, err) && v.is_int && v.i == 3, "integer division truncates (7 / 2 = 3)");
	check(eval("-7 / 2", {}, v, err) && v.i == -3, "toward zero like the preprocessor (-7 / 2 = -3)");
	check(eval("1.0 / 4", {}, v, err) && !v.is_int && v.d == 0.25, "a float makes it a float division");
	check(eval("D > 0 ? W / D : 1", { { "D", I(0) }, { "W", I(100) } }, v, err) && v.i == 1, "'?:' does not evaluate the branch it does not take");
	check(eval("D == 0 || W / D > 1", { { "D", I(0) }, { "W", I(100) } }, v, err) && v.i == 1, "'||' short-circuits");
	check(eval("D != 0 && W / D > 1", { { "D", I(0) }, { "W", I(100) } }, v, err) && v.i == 0, "'&&' short-circuits");
	check(!eval("W / D", { { "D", I(0) }, { "W", I(100) } }, v, err) && err == "division by zero", "a division by zero that is evaluated is an error");
	check(!eval("X + 1", {}, v, err) && err.find("unknown name 'X'") != std::string::npos, "an unknown name is an error");
	check(eval("defined(X) ? 1 : 2", {}, v, err) && v.i == 2 && eval("defined(W)", { { "W", I(1) } }, v, err) && v.i == 1, "defined()");
	check(eval("((1 + 2) * 3) % 4 == 1 && !(2 < 1)", {}, v, err) && v.i == 1, "precedence, parentheses, %, !");
	check(eval("(((RC_HALF_W + RC_PAD - 1) / RC_PAD) * RC_PAD)", { { "RC_HALF_W", I(480) }, { "RC_PAD", I(32) } }, v, err) && v.i == 480,
		"the effect's RC_TEX_W rounding");
	check(!eval("1 +", {}, v, err) && !eval("(1", {}, v, err) && !eval("1 2", {}, v, err), "syntax errors are reported");

	// ---- constant buffer packing (HLSL rules)
	ConstantLayout l;
	check(layout_constants({ { "a", "float" }, { "b", "float3" } }, l, err) && l.fields[1].offset == 4 && l.size == 16,
		"float then float3 share a 16-byte row (HLSL, not std140)");
	check(layout_constants({ { "a", "float2" }, { "b", "float3" } }, l, err) && l.fields[1].offset == 16 && l.size == 32,
		"a float3 that would cross a row starts the next one");
	check(layout_constants({ { "a", "float3" }, { "b", "float" }, { "c", "bool" }, { "d", "int2" } }, l, err) &&
		l.fields[1].offset == 12 && l.fields[2].offset == 16 && l.fields[3].offset == 20 && l.size == 32, "mixed scalars and vectors");
	check(!layout_constants({ { "a", "float4x4" } }, l, err), "matrices are refused");

	// ---- CPU offload: the settings buffer replaced by constants
	{
		check(layout_constants({ { "a", "float3" }, { "b", "bool" }, { "c", "int" }, { "d", "uint" } }, l, err), "a layout to build in");
		std::vector<uint8_t> values(l.size);
		const float a[3] = { 0.1f, -2.0f, 1e-20f };
		const int32_t rest[3] = { 1, -7, -1 };
		std::memcpy(values.data(), a, 12);
		std::memcpy(values.data() + l.fields[1].offset, &rest[0], 4);
		std::memcpy(values.data() + l.fields[2].offset, &rest[1], 4);
		std::memcpy(values.data() + l.fields[3].offset, &rest[2], 4);
		const std::string source = "before\ncbuffer CRCGI_Settings : register(b1)\n{\n    float3 a;\n};\nafter\n";
		std::string out;
		const bool ok = build_in_settings(source, l, values, out, err);
		float back[3] = {};
		const size_t at = out.find("float3 a = float3(");
		const bool parsed = at != std::string::npos && std::sscanf(out.c_str() + at, "float3 a = float3(%f, %f, %f)", &back[0], &back[1], &back[2]) == 3;
		check(ok && parsed && std::memcmp(a, back, 12) == 0, "floats built into a kernel come back bit for bit");
		check(out.find("static const bool b = true;") != std::string::npos && out.find("static const int c = -7;") != std::string::npos &&
			out.find("static const uint d = 4294967295u;") != std::string::npos, "bool, int and uint constants");
		check(out.rfind("before\n", 0) == 0 && out.find("after\n") != std::string::npos && out.find("cbuffer") == std::string::npos,
			"only the settings buffer is replaced");
		const float inf = std::numeric_limits<float>::infinity();
		std::memcpy(values.data(), &inf, 4);
		check(!build_in_settings(source, l, values, out, err) && !build_in_settings("no buffer", l, values, out, err),
			"a value that is no number, and a source without the buffer, are refused");
	}

	// Exercise the real interface as well as the small negative fixtures.
	if (argc == 2)
	{
		const auto folder = std::filesystem::path(argv[1]) / "Compute Shader";
		Manifest live;
		const bool loaded = load_manifest(folder / "CRCGI_Compute.compute.ini", live, err);
		check(loaded && live.textures.size() == 104 && live.passes.size() == 53, "the release manifest loads in the native reader");
		std::ifstream stream(folder / live.compute_file, std::ios::binary);
		const std::string source((std::istreambuf_iterator<char>(stream)), std::istreambuf_iterator<char>());
		for (int divisor : { 1, 2, 4 })
		{
			ResolvedManifest result;
			const bool ok = loaded && !source.empty() && resolve_manifest(live, source, 1919, 1079,
				[divisor](const std::string &key, std::string &val) {
					if (key != "CRCGI_RESOLUTION_DIVISOR") return false;
					val = std::to_string(divisor);
					return true;
				}, result, err);
			if (!ok) std::fprintf(stderr, "%s\n", err.c_str());
			check(ok, ("release manifest resolves at odd size and divisor " + std::to_string(divisor)).c_str());
		}
	}

	// ---- manifest checks
	const std::filesystem::path dir = std::filesystem::temp_directory_path() / "crcgi_core_tests";
	std::filesystem::create_directories(dir);
	const std::string good =
		"[Shader]\nTargetFX = T.fx\nTechnique = T\nComputeFile = T.hlsl\nEnableMacro = T_ON\n"
		"[Preprocessor]\nDIV = 4\n[Derived]\nW = BUFFER_WIDTH / DIV\n[ConstantBuffer]\nGain = float\n"
		"[Texture.A]\nRegister = 3\nWidth = W\nHeight = 8\nFormat = RGBA16F\nMipLevels = 3\n"
		"[Texture.APrev]\nRegister = 4\nWidth = W\nHeight = 8\nFormat = RGBA16F\nHistoryOf = A\n"
		"[Pass.P]\nKernel = CS_P\nDispatchX = (W + 7) / 8\nSRVs = *\nUAV0 = A\nCondition = Gain > 0.5\n";
	write(dir / "good.compute.ini", good);
	Manifest m;
	check(load_manifest(dir / "good.compute.ini", m, err), ("a valid manifest loads " + err).c_str());
	ResolvedManifest r;
	const bool resolved = resolve_manifest(m, "src", 1920, 1080, [](const std::string &n, std::string &val) {
		if (n == "DIV") { val = "2"; return true; } return false; }, r, err);
	check(resolved && r.textures[0].width == 960 && r.textures[0].levels == 3 && r.passes[0].groups[0] == 120,
		"ReShade's value of a definition wins over the default (DIV = 2: 960 wide, 120 groups)");
	check(resolved && r.textures[1].is_history && r.textures[1].history_partner == 0 && r.textures[1].levels == 3,
		"a history texture pairs with its current-frame texture and takes its mips");
	check(resolved && r.passes[0].runtime_conditions.size() == 1 && !r.passes[0].reads[0] && r.passes[0].reads[1],
		"a condition on a uniform is per frame; a pass does not read what it writes");
	check(resolved && !pass_enabled(r, r.passes[0], [](std::string_view, ExprValue &o) { o = ExprValue::from_double(0.25); return true; }) &&
		pass_enabled(r, r.passes[0], [](std::string_view, ExprValue &o) { o = ExprValue::from_double(0.75); return true; }),
		"the per-frame condition follows the setting");
	ResolvedManifest r2;
	resolve_manifest(m, "src", 1920, 1080, [](const std::string &, std::string &) { return false; }, r2, err);
	check(r2.compile_key != r.compile_key, "changed definitions change the compile key (the kernels are rebuilt)");
	{
		std::string typo = good;
		typo.replace(typo.find("Condition = Gain > 0.5"), 22, "Condition = Gain > 0.5 && Gian > 0");
		write(dir / "typo.compute.ini", typo);
		Manifest mt;
		ResolvedManifest rt;
		const bool loaded = load_manifest(dir / "typo.compute.ini", mt, err);
		check(loaded && !resolve_manifest(mt, "src", 1920, 1080, [](const std::string &, std::string &) { return false; }, rt, err) &&
			err.find("'Gian'") != std::string::npos, ("a per-frame condition naming neither a macro nor a setting is refused -> " + err).c_str());
	}

	struct BadCase { const char *what; std::string text; const char *expect; };
	const BadCase bad[] = {
		{ "a texture without Register", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nWidth=1\n[Pass.P]\nKernel=K\nUAV0=A\n", "Register is required" },
		{ "two textures on one register", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\n[Texture.B]\nRegister=3\n[Pass.P]\nKernel=K\nUAV0=A\n", "used twice" },
		{ "an output that is a history texture", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\n[Texture.B]\nRegister=4\nHistoryOf=A\n[Pass.P]\nKernel=K\nUAV0=B\n", "cannot be written" },
		{ "a gap in the outputs", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\n[Pass.P]\nKernel=K\nUAV1=A\n", "UAV0 is missing" },
		{ "an unknown key", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\nColour=1\n", "unknown key" },
		{ "IndirectBuffer", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\n[Pass.P]\nKernel=K\nUAV0=A\nIndirectBuffer=B\n", "not supported" },
		{ "an unknown format", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\nFormat=BC7\n[Pass.P]\nKernel=K\nUAV0=A\n", "unknown Format" },
	};
	for (const BadCase &b : bad)
	{
		write(dir / "bad.compute.ini", b.text);
		Manifest mb;
		const bool loaded = load_manifest(dir / "bad.compute.ini", mb, err);
		check(!loaded && err.find(b.expect) != std::string::npos && err.find("bad.compute.ini") != std::string::npos,
			("refused with file and reason: " + std::string(b.what) + " -> " + err).c_str());
	}

	// ---- DXVK detection
	{
		const std::string dxvk_like = std::string("\x00\x01some data DXVK_HUD more", 26);
		const std::string native = "d3d9 runtime data without the marker DXV K_";
		check(contains_dxvk_marker(reinterpret_cast<const uint8_t *>(dxvk_like.data()), dxvk_like.size()) &&
			!contains_dxvk_marker(reinterpret_cast<const uint8_t *>(native.data()), native.size()) && !contains_dxvk_marker(nullptr, 0),
			"DXVK's marker is found in a library's data, and only there");
		ApiTranslation t9;
		t9.game_api = "Direct3D 9";
		t9.dxvk = true;
		check(describe_api_translation(t9, "Vulkan", true).find("through DXVK") != std::string::npos, "a DXVK game is named as such");
		t9.dxvk = false;
		check(describe_api_translation(t9, "Direct3D 9", false).find("install ReShade for Vulkan") != std::string::npos,
			"a native Direct3D 9 game is told how to get compute");
	}

	// ---- UI profiles
	UIProfile p;
	p.set.pixel[0x0123456789ABCDEFull] = "Minimap";
	p.set.pixel[0xFEDCBA9876543210ull] = "Bad; label=[x]";
	p.set.vertex[0x42ull] = "";
	p.block_ui_emission = false;
	const std::filesystem::path pp = profile_path(dir, "Some Game.exe");
	check(utf8(pp.filename()) == "Some Game_CRCGI_UI.ini" && utf8(pp.parent_path().filename()) == "CRCGI_UI_Profiles", "profile file name");
	check(save_profile(pp, p, err), "a profile is saved");
	UIProfile q;
	check(load_profile(pp, q, err) && q.set.pixel.size() == 2 && q.set.vertex.size() == 1 && q.set.pixel[0x0123456789ABCDEFull] == "Minimap" &&
		!q.block_ui_emission && q.frame_generation_guard, "it reads back the same (hashes, labels, settings)");
	check(read(pp).rfind("; CRCGI__SHADER_EXCLUDE_File\n", 0) == 0 && read(pp).find("Metadata") == std::string::npos, "a profile holds the comment and its lines, no metadata");
	check(q.set.pixel[0xFEDCBA9876543210ull] == "Bad  label  x", "labels lose the characters the format uses");
	UIProfile other;
	other.set.pixel[0x0123456789ABCDEFull] = "Other name";
	other.set.pixel[0x99ull] = "New";
	other.set.vertex[0x42ull] = "Text";
	const size_t added = merge_profile(q, other);
	check(added == 1 && q.set.pixel[0x0123456789ABCDEFull] == "Minimap" && q.set.vertex[0x42ull] == "Text",
		"merge adds new shaders, keeps existing labels, fills empty ones");
	// fog layers: kept apart from the UI exclusions, saved, read back and merged
	UIProfile f;
	f.set.fog[0x55ull] = "Fog";
	f.set.fog[0x0123456789ABCDEFull] = "also UI";
	f.set.pixel[0x0123456789ABCDEFull] = "UI";
	check(save_profile(dir / "fog.ini", f, err) && load_profile(dir / "fog.ini", q, err) && q.set.fog.size() == 1 && q.set.fog[0x55ull] == "Fog" &&
		q.set.pixel.size() == 1, "fog layers read back; a shader listed as UI and fog is UI");
	UIProfile g;
	g.set.pixel[0x55ull] = "now UI";
	g.set.fog[0x66ull] = "more fog";
	merge_profile(q, g);
	check(q.set.pixel.count(0x55ull) && !q.set.fog.count(0x55ull) && q.set.fog.count(0x66ull), "merging keeps a shader in one list (UI wins)");
	write(dir / "broken.ini", "[ExcludedPixelShaders]\nNOTAHASH = x\n");
	check(!load_profile(dir / "broken.ini", q, err) && err.find("not a shader hash") != std::string::npos, "a malformed hash is refused");

	// ---- paths typed or pasted, optimization presets
	check(clean_path_text("  \"C:\\Games\\a b.ini\"  ") == "C:\\Games\\a b.ini" && clean_path_text("'x.ini'") == "x.ini" &&
		clean_path_text("plain.ini") == "plain.ini" && clean_path_text("\"") == "\"", "pasted paths lose their quotes and spaces");
	check(depth::half_to_float(0x3c00) == 1.0f && depth::half_to_float(0x0001) == 0x1p-24f, "depth readback half decoding");
	check(depth::reversed(1.01f) && !depth::reversed(0.99f), "reversed flag survives a negative top-bottom difference");
	check(!depth::valid(0.2f, 0) && !depth::valid(depth::half_to_float(0x7c00), 1) && depth::valid(1.02f, 0.1f), "flat and invalid depth samples ignored");
	write(dir / "legacy.ini", "[FogPixelShaders]\n0000000000000055 = Layer\n");
	check(load_profile(dir / "legacy.ini", q, err) && q.set.fog.count(0x55ull), "legacy translucent selections retained");
	write(dir / "v4.ini", "[Metadata]\nGame = x\nUpdated = 2026-01-01 10:00:00\n[Settings]\nBlockUIEmission = 0\n");
	check(load_profile(dir / "v4.ini", q, err) && !q.block_ui_emission, "a profile of an older version loads, its metadata is skipped");
	OptimizationPreset op;
	op.runtime = kGICheckerboarding;
	op.compiled["CRCGI_TILE_GEOFULL"] = "0";
	op.compiled["CRCGI_OCCLUSION_DIVISOR"] = "2";
	op.quality["TemporalFrames"] = 12.0f;
	op.quality["StepsNear"] = 8.0f;
	const std::filesystem::path opp = optimization_preset_path(dir, "Some: Game.exe");
	check(utf8(opp.parent_path().filename()) == "CRCGI_Optimization_Presets" && utf8(opp.filename()).find(':') == std::string::npos &&
		utf8(opp.filename()).find("_CRCGI_PERF.ini") != std::string::npos, "preset file name (no ':')");
	check(save_optimization_preset(opp, op, err), "a preset is saved");
	check(read(opp).rfind("; CRCGI_PERF_File\n", 0) == 0 && read(opp).find("Metadata") == std::string::npos, "a preset holds the comment and its lines, no metadata");
	check(!load_profile(opp, q, err), "an optimization preset cannot replace an exclusion profile");
	UIProfile empty;
	check(save_profile(dir / "empty.ini", empty, err) && load_profile(dir / "empty.ini", q, err) && q.set.empty(), "intentionally empty exclusion profile round-trips");
	OptimizationPreset oq;
	check(load_optimization_preset(opp, oq, err) && oq.runtime == kGICheckerboarding && oq.compiled == op.compiled &&
		oq.quality == op.quality, "a preset reads back the same");
	write(dir / "partial.ini", "[Compiled]\nCRCGI_OCCLUSION_BLUR_STEP = 2\n");
	check(load_optimization_preset(dir / "partial.ini", oq, err) && !oq.runtime_present, "a partial preset preserves absent runtime switches");
	const auto unicode_path = dir / path_from_utf8("test-نور.ini");
	check(save_optimization_preset(unicode_path, op, err) && save_optimization_preset(unicode_path, op, err) &&
		load_optimization_preset(unicode_path, oq, err) && oq.compiled == op.compiled, "Unicode preset saved and replaced");
	write(dir / "p_bad_name.ini", "[Compiled]\nBUFFER_WIDTH = 1\n");
	check(!load_optimization_preset(dir / "p_bad_name.ini", oq, err) && err.find("CRCGI_") != std::string::npos, "a preset may only set CRCGI_ switches");
	write(dir / "p_bad_value.ini", "[Compiled]\nCRCGI_TILE_FLOW = 1; x\nCRCGI_FUSE_SKY = yes\n");
	check(!load_optimization_preset(dir / "p_bad_value.ini", oq, err), "a preset switch needs a whole number");
	write(dir / "p_bad_runtime.ini", "[Runtime]\nGICheckerboarding = 2\n");
	check(!load_optimization_preset(dir / "p_bad_runtime.ini", oq, err), "a runtime switch is 0 or 1");
	write(dir / "p_empty.ini", "[Metadata]\nGame = x\n");
	check(!load_optimization_preset(dir / "p_empty.ini", oq, err) && err.find("no [Runtime]") != std::string::npos, "an empty preset is refused");
	write(dir / "p_ui.ini", "[ExcludedPixelShaders]\n0123456789ABCDEF = x\n");
	check(!load_optimization_preset(dir / "p_ui.ini", oq, err), "a UI profile is not taken for a preset");

	// ---- the two folders
	{
		const std::filesystem::path root = dir / "folders", ui = profile_folder(root), perf = optimization_preset_folder(root);
		check(list_profiles(ui).empty() && list_optimization_presets(perf).empty() && std::filesystem::is_directory(ui) && std::filesystem::is_directory(perf),
			"missing folders are made, empty");
		UIProfile a;
		a.set.pixel[1] = "x";
		save_profile(ui / "a.ini", a, err);
		save_optimization_preset(ui / "b.ini", op, err);
		write(ui / "ReShadePreset.ini", "PreprocessorDefinitions=\nTechniques=CRCGI\n[CRCGI_Compute.fx]\nIntensity=1.200000\n");
		write(ui / "c.ini", "; CRCGI__SHADER_EXCLUDE_File\n");
		write(ui / "d.txt", "[Settings]\nBlockUIEmission = 1\n");
		std::filesystem::create_directories(ui / "folder.ini");
		check(list_profiles(ui) == std::vector<std::filesystem::path>{ ui / "a.ini" }, "only files with exclusion lines are listed (the comment alone does not count)");
		check(list_optimization_presets(ui) == std::vector<std::filesystem::path>{ ui / "b.ini" }, "only files with optimization lines are listed");
		check(preset_file(ui, "  my game ") == ui / "my game.ini" && preset_file(ui, "x.INI") == ui / "x.INI" && preset_file(ui, " ").empty(), "a typed name is a file of the folder");
		check(preset_file(ui, "../../x").parent_path() == ui && preset_file(ui, "..").empty(), "a typed name does not leave the folder");
		const std::filesystem::path full = std::filesystem::absolute(dir / "shared.ini");
		check(preset_file(ui, "\"" + utf8(full) + "\"") == full, "a full path is taken as it is");
	}

	// ---- automatic depth setup: a room (floor, ceiling, walls, two turned boxes) seen through projections of any far / near ratio
	{
		const auto room = [](double yaw, double pitch, double ratio, double assumed, bool flip, bool reversed_wrong, bool terrain) {
			depth::DepthPicture p;
			p.width = 480;
			p.height = 270;
			p.z.resize(480 * 270);
			const double t = std::tan(30.0 * 3.14159265358979 / 180.0), n = 0.1, f = n * ratio;
			for (int y = 0; y < 270; ++y)
				for (int x = 0; x < 480; ++x)
				{
					double r[3] = { ((x + 0.5) / 480 * 2 - 1) * t * 480 / 270, -((y + 0.5) / 270 * 2 - 1) * t, 1 };
					const double cp = std::cos(pitch), sp = std::sin(pitch), cy = std::cos(yaw), sy = std::sin(yaw);
					const double ry = r[1] * cp - r[2] * sp, rz = r[1] * sp + r[2] * cp;
					const double w[3] = { r[0] * cy + rz * sy, ry, -r[0] * sy + rz * cy };
					double z = 1e9;
					const auto plane = [&](double a, double b, double c, double d) { const double k = a * w[0] + b * w[1] + c * w[2]; if (k * d > 0 && d / k < z) z = d / k; };
					if (terrain)
					{
						if (w[1] < 0) z = -1.7 / w[1] * (1.0 + 0.25 * std::sin(x * 0.11) * std::cos(y * 0.13 + x * 0.05));
						z = std::min(z, 14.0 + 5.0 * std::sin(x * 0.07 + y * 0.05));
					}
					else
					{
						plane(0, 1, 0, -1.6); plane(0, 1, 0, 1.6); plane(1, 0, 0, 3.0); plane(1, 0, 0, -3.4); plane(0, 0, 1, 14.0); plane(0, 0, 1, -4.0);
						for (int b = 0; b < 2; ++b)                       // boxes: slabs
						{
							const double c[3] = { b ? 1.1 : -1.3, b ? -1.0 : -0.8, b ? 5.0 : 7.5 }, h[3] = { 0.6, b ? 0.6 : 0.8, 0.6 }, a = b ? 0.5 : -0.7;
							const double o[3] = { -(c[0] * std::cos(a) - c[2] * std::sin(a)), -c[1], -(c[0] * std::sin(a) + c[2] * std::cos(a)) };
							const double e[3] = { w[0] * std::cos(a) - w[2] * std::sin(a), w[1], w[0] * std::sin(a) + w[2] * std::cos(a) };
							double lo = 0, hi = 1e9;
							for (int k = 0; k < 3; ++k) { double t0 = (-h[k] - o[k]) / e[k], t1 = (h[k] - o[k]) / e[k]; if (t0 > t1) std::swap(t0, t1); lo = std::max(lo, t0); hi = std::min(hi, t1); }
							if (lo < hi && lo > 0) z = std::min(z, lo);
						}
					}
					z = std::min(z, f);
					double d = f / (f - n) * (1 - n / z);
					if (reversed_wrong) d = 1 - d;
					p.z[static_cast<size_t>(flip ? 269 - y : y) * 480 + x] = static_cast<float>(std::max(d / (assumed - d * (assumed - 1)), 1e-4));
				}
			return p;
		};
		const auto views = [&](double ratio, double assumed, bool flip = false, bool wrong = false, bool terrain = false) {
			std::vector<depth::DepthPicture> v;
			for (int i = 0; i < 3; ++i)
				v.push_back(room(0.35 + 0.12 * i, 0.1, ratio, assumed, flip, wrong, terrain));
			return v;
		};
		bool right = true, found = true;
		for (const double ratio : { 300.0, 1000.0, 5000.0, 50000.0 })
		{
			const depth::DepthFindings same = depth::analyse_depth(views(ratio, ratio), static_cast<float>(ratio), 60.0f);
			right &= same.usable && !same.reversed && !same.upside_down && same.far_plane == 0.0f && same.far_plane_checked;
			for (const double assumed : { 100.0, 1000.0, 20000.0 })
				if (assumed / ratio > 4.0 || ratio / assumed > 4.0)
				{
					// 10 degrees of error in the field of view must not matter.
					const depth::DepthFindings f = depth::analyse_depth(views(ratio, assumed), static_cast<float>(assumed), 70.0f);
					// What bends the picture is 1 / far plane: most of that error must be gone. In this small room (14 m) a far plane of 1000
					// is within the noise of the right one whatever the game's is, so no change is a right answer there.
					const double error = std::fabs(1.0 / assumed - 1.0 / ratio), left = std::fabs(1.0 / (f.far_plane > 0.0f ? f.far_plane : assumed) - 1.0 / ratio);
					const bool ok = f.usable && (left < 0.25 * error || error <= 1.0e-3);
					found &= ok;
					if (!ok) std::printf("      far / near %.0f read with %.0f: %.0f\n", ratio, assumed, f.far_plane);
				}
		}
		check(right, "depth: a right setup is left alone (far / near 300 .. 50000)");
		check(found, "depth: a wrong far plane is found, also with the field of view 10 degrees off");
		check(depth::analyse_depth(views(1000, 1000, false, true), 1000.0f, 60.0f).reversed, "depth: a wrong RESHADE_DEPTH_INPUT_IS_REVERSED is found");
		const depth::DepthFindings bumpy = depth::analyse_depth(views(1000, 1000, false, false, true), 1000.0f, 60.0f);
		check(bumpy.usable && !bumpy.reversed && !bumpy.upside_down && bumpy.far_plane == 0.0f, "depth: terrain without flat surfaces changes nothing");
		const depth::DepthFindings flipped = depth::analyse_depth(views(1000, 1000, true, false, true), 1000.0f, 60.0f);
		check(flipped.upside_down && !flipped.reversed, "depth: an upside down buffer is found");
		std::vector<depth::DepthPicture> flat = { { 480, 270, std::vector<float>(480 * 270, 1.0f) } };
		check(!depth::analyse_depth(flat, 1000.0f, 60.0f).usable, "depth: an empty buffer is no verdict");
	}

	std::filesystem::remove_all(dir);
	std::printf("\n%d passed, %d failed\n", g_passed, g_failed);
	return g_failed ? 1 : 0;
}
