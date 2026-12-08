// Forced into every translation unit of the binding test (-include) on standard libraries without C++20's std::atomic<std::shared_ptr>
// (libc++ as of LLVM 23). MSVC's STL, which builds the add-on, has it; this mutex-backed version only lets the test build elsewhere.
#pragma once

#include <atomic>
#include <memory>
#include <mutex>

#if defined(_LIBCPP_VERSION)
namespace std
{
	template <typename T>
	struct atomic<shared_ptr<T>>
	{
		atomic() = default;
		shared_ptr<T> load(memory_order = memory_order_seq_cst) const { lock_guard<mutex> l(_m); return _p; }
		void store(shared_ptr<T> p, memory_order = memory_order_seq_cst) { lock_guard<mutex> l(_m); _p = std::move(p); }
		operator shared_ptr<T>() const { return load(); }
	private:
		mutable mutex _m;
		shared_ptr<T> _p;
	};
}
#endif
