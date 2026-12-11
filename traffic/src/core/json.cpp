#include "json.h"

#include <cctype>
#include <cstdlib>
#include <stdexcept>

namespace twin_traffic::json {

namespace {

const Value kNull{};
const std::string kEmpty{};

class Parser {
public:
	explicit Parser(std::string_view t) : t_(t) {}

	Value document() {
		Value v = value(0);
		ws();
		if (i_ != t_.size()) fail("trailing characters");
		return v;
	}

private:
	std::string_view t_;
	size_t i_ = 0;

	[[noreturn]] void fail(const char *what) const {
		throw std::runtime_error(std::string("JSON: ") + what + " at offset " + std::to_string(i_));
	}
	void ws() {
		while (i_ < t_.size() && (t_[i_] == ' ' || t_[i_] == '\n' || t_[i_] == '\r' || t_[i_] == '\t')) ++i_;
	}
	char peek() {
		ws();
		if (i_ >= t_.size()) fail("unexpected end");
		return t_[i_];
	}
	void expect(char c) {
		if (peek() != c) fail("unexpected character");
		++i_;
	}
	bool literal(std::string_view word) {
		if (t_.substr(i_, word.size()) != word) return false;
		i_ += word.size();
		return true;
	}

	Value value(int depth) {
		if (depth > 256) fail("nesting too deep");
		Value v;
		const char c = peek();
		if (c == '{') {
			v.type = Value::Type::Object;
			++i_;
			if (peek() == '}') { ++i_; return v; }
			for (;;) {
				if (peek() != '"') fail("expected a key");
				std::string key = string();
				expect(':');
				v.object.emplace_back(std::move(key), value(depth + 1));
				const char d = peek();
				++i_;
				if (d == '}') break;
				if (d != ',') fail("expected , or }");
			}
		} else if (c == '[') {
			v.type = Value::Type::Array;
			++i_;
			if (peek() == ']') { ++i_; return v; }
			for (;;) {
				v.array.push_back(value(depth + 1));
				const char d = peek();
				++i_;
				if (d == ']') break;
				if (d != ',') fail("expected , or ]");
			}
		} else if (c == '"') {
			v.type = Value::Type::String;
			v.string = string();
		} else if (literal("true")) {
			v.type = Value::Type::Bool;
			v.boolean = true;
		} else if (literal("false")) {
			v.type = Value::Type::Bool;
		} else if (literal("null")) {
		} else {
			v.type = Value::Type::Number;
			const size_t start = i_;
			while (i_ < t_.size() && (std::isdigit((unsigned char)t_[i_]) || t_[i_] == '-' || t_[i_] == '+' ||
					t_[i_] == '.' || t_[i_] == 'e' || t_[i_] == 'E'))
				++i_;
			if (i_ == start) fail("unexpected character");
			const std::string num(t_.substr(start, i_ - start));
			char *end = nullptr;
			v.number = std::strtod(num.c_str(), &end);
			if (end != num.c_str() + num.size()) fail("bad number");
		}
		return v;
	}

	static void utf8(std::string &out, uint32_t cp) {
		if (cp < 0x80) {
			out += char(cp);
		} else if (cp < 0x800) {
			out += char(0xC0 | (cp >> 6));
			out += char(0x80 | (cp & 0x3F));
		} else if (cp < 0x10000) {
			out += char(0xE0 | (cp >> 12));
			out += char(0x80 | ((cp >> 6) & 0x3F));
			out += char(0x80 | (cp & 0x3F));
		} else {
			out += char(0xF0 | (cp >> 18));
			out += char(0x80 | ((cp >> 12) & 0x3F));
			out += char(0x80 | ((cp >> 6) & 0x3F));
			out += char(0x80 | (cp & 0x3F));
		}
	}
	uint32_t hex4() {
		if (i_ + 4 > t_.size()) fail("bad \\u escape");
		uint32_t v = 0;
		for (int k = 0; k < 4; ++k) {
			const char h = t_[i_++];
			v <<= 4;
			if (h >= '0' && h <= '9') v |= uint32_t(h - '0');
			else if (h >= 'a' && h <= 'f') v |= uint32_t(h - 'a' + 10);
			else if (h >= 'A' && h <= 'F') v |= uint32_t(h - 'A' + 10);
			else fail("bad \\u escape");
		}
		return v;
	}
	std::string string() {
		expect('"');
		std::string out;
		for (;;) {
			if (i_ >= t_.size()) fail("unterminated string");
			const char c = t_[i_++];
			if (c == '"') break;
			if (c != '\\') { out += c; continue; }
			if (i_ >= t_.size()) fail("unterminated string");
			const char e = t_[i_++];
			switch (e) {
				case '"': out += '"'; break;
				case '\\': out += '\\'; break;
				case '/': out += '/'; break;
				case 'b': out += '\b'; break;
				case 'f': out += '\f'; break;
				case 'n': out += '\n'; break;
				case 'r': out += '\r'; break;
				case 't': out += '\t'; break;
				case 'u': {
					uint32_t cp = hex4();
					if (cp >= 0xD800 && cp < 0xDC00 && i_ + 6 <= t_.size() && t_[i_] == '\\' && t_[i_ + 1] == 'u') {
						i_ += 2;
						const uint32_t lo = hex4();
						cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
					}
					utf8(out, cp);
					break;
				}
				default: fail("bad escape");
			}
		}
		return out;
	}
};

} // namespace

const Value *Value::find(std::string_view key) const {
	if (type != Type::Object) return nullptr;
	for (const auto &kv : object)
		if (kv.first == key) return &kv.second;
	return nullptr;
}

const Value &Value::operator[](std::string_view key) const {
	const Value *v = find(key);
	return v ? *v : kNull;
}

const Value &Value::operator[](size_t index) const {
	return (type == Type::Array && index < array.size()) ? array[index] : kNull;
}

const std::string &Value::str() const { return type == Type::String ? string : kEmpty; }

Value parse(std::string_view text) { return Parser(text).document(); }

} // namespace twin_traffic::json
