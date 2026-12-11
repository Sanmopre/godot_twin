// Minimal JSON reader for tileset.json and glTF headers (traffic module: no dependency on the core's libraries).
#pragma once

#include <cstdint>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace twin_traffic::json {

struct Value {
	enum class Type : uint8_t { Null, Bool, Number, String, Array, Object };
	Type type = Type::Null;
	bool boolean = false;
	double number = 0.0;
	std::string string;
	std::vector<Value> array;
	std::vector<std::pair<std::string, Value>> object;

	bool is_null() const { return type == Type::Null; }
	bool is_number() const { return type == Type::Number; }
	bool is_string() const { return type == Type::String; }
	bool is_array() const { return type == Type::Array; }
	bool is_object() const { return type == Type::Object; }

	// Member lookup: nullptr when this is not an object or has no such key.
	const Value *find(std::string_view key) const;
	// Member / element, or a shared null value.
	const Value &operator[](std::string_view key) const;
	const Value &operator[](size_t index) const;
	size_t size() const { return type == Type::Array ? array.size() : (type == Type::Object ? object.size() : 0); }

	double num(double fallback = 0.0) const { return type == Type::Number ? number : fallback; }
	int64_t integer(int64_t fallback = 0) const { return type == Type::Number ? int64_t(number) : fallback; }
	const std::string &str() const;  // empty unless a string
	bool flag(bool fallback = false) const { return type == Type::Bool ? boolean : fallback; }
};

// Throws std::runtime_error with the offset on malformed input.
Value parse(std::string_view text);

} // namespace twin_traffic::json
