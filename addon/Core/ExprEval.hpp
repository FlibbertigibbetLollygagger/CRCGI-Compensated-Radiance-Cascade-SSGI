// CRCGI Compute Offload: the manifest's expression evaluator.
//
// Grammar (C preprocessor arithmetic plus floats):  ternary := or ('?' ternary ':' ternary)?   or := and ('||' and)*
//   and := cmp ('&&' cmp)*   cmp := add (('=='|'!='|'<'|'>'|'<='|'>=') add)*   add := mul (('+'|'-') mul)*
//   mul := unary (('*'|'/'|'%') unary)*   unary := ('-'|'+'|'!') unary | primary   primary := number | name | defined(name) | '(' ternary ')'
// Integers stay integers (division truncates toward zero, like the preprocessor sizes of a ReShade effect); a float anywhere makes the
// result a float. '?:', '&&' and '||' evaluate only the branch they take, so 'D > 0 ? W / D : 1' is safe with D = 0.
#pragma once

#include <cstdint>
#include <functional>
#include <string>
#include <string_view>

namespace crcgi
{
	struct ExprValue
	{
		bool is_int = true;
		int64_t i = 0;
		double d = 0.0;

		static ExprValue from_int(int64_t v) { ExprValue r; r.is_int = true; r.i = v; r.d = static_cast<double>(v); return r; }
		static ExprValue from_double(double v) { ExprValue r; r.is_int = false; r.d = v; r.i = static_cast<int64_t>(v); return r; }
		double as_double() const { return is_int ? static_cast<double>(i) : d; }
		bool truthy() const { return is_int ? i != 0 : d != 0.0; }
	};

	// Looks a name up; returns false if it is not defined.
	using ExprLookup = std::function<bool(std::string_view name, ExprValue &out)>;

	// Evaluates 'expr'. On failure returns false and sets 'error' (unknown name, division by zero, syntax).
	bool evaluate(std::string_view expr, const ExprLookup &lookup, ExprValue &out, std::string &error);

	// Parses a preprocessor value ("4", "1000.0", "(1.0 / 1920)") as a number; false if it is not one.
	bool parse_number(std::string_view text, ExprValue &out);

	// Calls 'fn' for every identifier in 'expr' (names after 'defined' included).
	void for_each_identifier(std::string_view expr, const std::function<void(std::string_view)> &fn);
}
