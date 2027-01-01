// CRCGI Compute Offload: recursive-descent evaluator of manifest expressions (grammar in ExprEval.hpp).
#include "ExprEval.hpp"

#include <cctype>
#include <cmath>
#include <cstdlib>
#include <vector>

namespace crcgi
{
	namespace
	{
		struct Token
		{
			enum Kind { number, name, op, end } kind = end;
			std::string_view text;
			ExprValue value;
		};

		bool is_name_start(char c) { return std::isalpha(static_cast<unsigned char>(c)) || c == '_'; }
		bool is_name_char(char c) { return std::isalnum(static_cast<unsigned char>(c)) || c == '_'; }

		bool tokenize(std::string_view s, std::vector<Token> &out, std::string &error)
		{
			size_t i = 0;
			while (i < s.size())
			{
				const char c = s[i];
				if (c == ' ' || c == '\t' || c == '\r' || c == '\n')
				{
					++i;
					continue;
				}
				Token t;
				if (std::isdigit(static_cast<unsigned char>(c)) || (c == '.' && i + 1 < s.size() && std::isdigit(static_cast<unsigned char>(s[i + 1]))))
				{
					size_t j = i;
					bool is_float = false;
					while (j < s.size() && std::isdigit(static_cast<unsigned char>(s[j])))
						++j;
					if (j < s.size() && s[j] == '.')
					{
						is_float = true;
						++j;
						while (j < s.size() && std::isdigit(static_cast<unsigned char>(s[j])))
							++j;
					}
					if (j < s.size() && (s[j] == 'e' || s[j] == 'E'))
					{
						size_t k = j + 1;
						if (k < s.size() && (s[k] == '+' || s[k] == '-'))
							++k;
						if (k < s.size() && std::isdigit(static_cast<unsigned char>(s[k])))
						{
							is_float = true;
							j = k;
							while (j < s.size() && std::isdigit(static_cast<unsigned char>(s[j])))
								++j;
						}
					}
					const std::string num(s.substr(i, j - i));
					if (j < s.size() && (s[j] == 'f' || s[j] == 'F'))
					{
						is_float = true;
						++j;                                   // 1.0f
					}
					else if (j < s.size() && (s[j] == 'u' || s[j] == 'U' || s[j] == 'l' || s[j] == 'L'))
						++j;                                   // 1u
					t.kind = Token::number;
					t.value = is_float ? ExprValue::from_double(std::strtod(num.c_str(), nullptr))
					                   : ExprValue::from_int(std::strtoll(num.c_str(), nullptr, 10));
					t.text = s.substr(i, j - i);
					i = j;
				}
				else if (is_name_start(c))
				{
					size_t j = i + 1;
					while (j < s.size() && is_name_char(s[j]))
						++j;
					t.kind = Token::name;
					t.text = s.substr(i, j - i);
					i = j;
				}
				else
				{
					static const char *two[] = { "&&", "||", "==", "!=", "<=", ">=" };
					t.kind = Token::op;
					t.text = s.substr(i, 1);
					for (const char *op : two)
						if (s.substr(i, 2) == op)
							t.text = s.substr(i, 2);
					if (t.text.size() == 1 && std::string_view("+-*/%()<>!?:").find(c) == std::string_view::npos)
					{
						error = "unexpected character '" + std::string(1, c) + "'";
						return false;
					}
					i += t.text.size();
				}
				out.push_back(t);
			}
			out.push_back(Token{});
			return true;
		}

		class Parser
		{
		public:
			Parser(const std::vector<Token> &toks, const ExprLookup &lookup) : _t(toks), _lookup(lookup) {}

			bool run(ExprValue &out, std::string &error)
			{
				out = ternary();
				if (_error.empty() && _t[_i].kind != Token::end)
					_error = "unexpected '" + std::string(_t[_i].text) + "'";
				error = _error;
				return _error.empty();
			}

		private:
			const std::vector<Token> &_t;
			const ExprLookup &_lookup;
			size_t _i = 0;
			int _skip = 0;               // > 0 inside a branch that is not taken: no lookups fail, no division errors
			std::string _error;

			bool is_op(std::string_view op) const { return _t[_i].kind == Token::op && _t[_i].text == op; }
			void expect(std::string_view op)
			{
				if (is_op(op))
					++_i;
				else if (_error.empty())
					_error = "expected '" + std::string(op) + "'";
			}

			static ExprValue arith(const ExprValue &a, const ExprValue &b, char op, bool &div_zero)
			{
				div_zero = false;
				if (a.is_int && b.is_int)
				{
					switch (op)
					{
					case '+': return ExprValue::from_int(a.i + b.i);
					case '-': return ExprValue::from_int(a.i - b.i);
					case '*': return ExprValue::from_int(a.i * b.i);
					case '/': if (b.i == 0) { div_zero = true; return ExprValue::from_int(0); } return ExprValue::from_int(a.i / b.i);
					default:  if (b.i == 0) { div_zero = true; return ExprValue::from_int(0); } return ExprValue::from_int(a.i % b.i);
					}
				}
				const double x = a.as_double(), y = b.as_double();
				switch (op)
				{
				case '+': return ExprValue::from_double(x + y);
				case '-': return ExprValue::from_double(x - y);
				case '*': return ExprValue::from_double(x * y);
				case '/': if (y == 0.0) { div_zero = true; return ExprValue::from_double(0.0); } return ExprValue::from_double(x / y);
				default:  if (y == 0.0) { div_zero = true; return ExprValue::from_double(0.0); } return ExprValue::from_double(std::fmod(x, y));
				}
			}

			ExprValue ternary()
			{
				const ExprValue c = lor();
				if (!is_op("?"))
					return c;
				++_i;
				const bool take = c.truthy();
				_skip += take ? 0 : 1;
				const ExprValue a = ternary();
				_skip -= take ? 0 : 1;
				expect(":");
				_skip += take ? 1 : 0;
				const ExprValue b = ternary();
				_skip -= take ? 1 : 0;
				return take ? a : b;
			}
			ExprValue lor()
			{
				ExprValue v = land();
				while (is_op("||"))
				{
					++_i;
					const bool known = v.truthy();
					_skip += known ? 1 : 0;
					const ExprValue r = land();
					_skip -= known ? 1 : 0;
					v = ExprValue::from_int(known || r.truthy());
				}
				return v;
			}
			ExprValue land()
			{
				ExprValue v = cmp();
				while (is_op("&&"))
				{
					++_i;
					const bool known_false = !v.truthy();
					_skip += known_false ? 1 : 0;
					const ExprValue r = cmp();
					_skip -= known_false ? 1 : 0;
					v = ExprValue::from_int(!known_false && r.truthy());
				}
				return v;
			}
			ExprValue cmp()
			{
				ExprValue v = add();
				for (;;)
				{
					const char *ops[] = { "==", "!=", "<=", ">=", "<", ">" };
					const char *found = nullptr;
					for (const char *op : ops)
						if (is_op(op))
							found = op;
					if (!found)
						return v;
					++_i;
					const ExprValue r = add();
					const double a = v.as_double(), b = r.as_double();
					bool res;
					const std::string_view op(found);
					if (v.is_int && r.is_int)
						res = op == "==" ? v.i == r.i : op == "!=" ? v.i != r.i : op == "<=" ? v.i <= r.i : op == ">=" ? v.i >= r.i : op == "<" ? v.i < r.i : v.i > r.i;
					else
						res = op == "==" ? a == b : op == "!=" ? a != b : op == "<=" ? a <= b : op == ">=" ? a >= b : op == "<" ? a < b : a > b;
					v = ExprValue::from_int(res);
				}
			}
			ExprValue add()
			{
				ExprValue v = mul();
				while (is_op("+") || is_op("-"))
				{
					const char op = _t[_i++].text[0];
					bool dz;
					v = arith(v, mul(), op, dz);
				}
				return v;
			}
			ExprValue mul()
			{
				ExprValue v = unary();
				while (is_op("*") || is_op("/") || is_op("%"))
				{
					const char op = _t[_i++].text[0];
					bool dz;
					v = arith(v, unary(), op, dz);
					if (dz && _skip == 0 && _error.empty())
						_error = "division by zero";
				}
				return v;
			}
			ExprValue unary()
			{
				if (is_op("-"))
				{
					++_i;
					const ExprValue v = unary();
					return v.is_int ? ExprValue::from_int(-v.i) : ExprValue::from_double(-v.d);
				}
				if (is_op("+"))
				{
					++_i;
					return unary();
				}
				if (is_op("!"))
				{
					++_i;
					return ExprValue::from_int(!unary().truthy());
				}
				return primary();
			}
			ExprValue primary()
			{
				const Token &t = _t[_i];
				if (t.kind == Token::number)
				{
					++_i;
					return t.value;
				}
				if (is_op("("))
				{
					++_i;
					const ExprValue v = ternary();
					expect(")");
					return v;
				}
				if (t.kind == Token::name)
				{
					++_i;
					if (t.text == "defined")
					{
						const bool paren = is_op("(");
						if (paren)
							++_i;
						if (_t[_i].kind != Token::name)
						{
							if (_error.empty())
								_error = "defined() needs a name";
							return ExprValue::from_int(0);
						}
						ExprValue ignored;
						const bool def = _lookup(_t[_i].text, ignored);
						++_i;
						if (paren)
							expect(")");
						return ExprValue::from_int(def);
					}
					ExprValue v;
					if (!_lookup(t.text, v))
					{
						if (_skip == 0 && _error.empty())
							_error = "unknown name '" + std::string(t.text) + "'";
						return ExprValue::from_int(0);
					}
					return v;
				}
				if (_error.empty())
					_error = t.kind == Token::end ? "unexpected end of expression" : "unexpected '" + std::string(t.text) + "'";
				if (t.kind != Token::end)      // the end token stays: everything after reads it, not past the list
					++_i;
				return ExprValue::from_int(0);
			}
		};
	}

	bool evaluate(std::string_view expr, const ExprLookup &lookup, ExprValue &out, std::string &error)
	{
		std::vector<Token> toks;
		if (!tokenize(expr, toks, error))
			return false;
		if (toks.size() == 1)
		{
			error = "empty expression";
			return false;
		}
		Parser p(toks, lookup);
		return p.run(out, error);
	}

	bool parse_number(std::string_view text, ExprValue &out)
	{
		std::string error;
		return evaluate(text, [](std::string_view, ExprValue &) { return false; }, out, error);
	}

	void for_each_identifier(std::string_view expr, const std::function<void(std::string_view)> &fn)
	{
		std::vector<Token> toks;
		std::string error;
		if (!tokenize(expr, toks, error))
			return;
		for (const Token &t : toks)
			if (t.kind == Token::name && t.text != "defined")
				fn(t.text);
	}
}
