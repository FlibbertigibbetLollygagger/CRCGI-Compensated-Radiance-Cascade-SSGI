// A mock of ReShade's device, command list, queue and effect runtime for the binding test. It behaves like ReShade's own Direct3D 11,
// Direct3D 12 and Vulkan back ends where the add-on depends on them (each rule names the ReShade source it follows), and checks what a
// debug layer would: resource states, descriptors that are missing or of the wrong type, and resources or descriptors the GPU may still
// read when they are changed or destroyed. The GPU runs kLatency frames behind the CPU.
#pragma once

#include "Stubs.hpp"

#include <atomic>
#include <mutex>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <functional>
#include <map>
#include <set>
#include <sstream>
#include <cstdio>
#include <string>
#include <unordered_map>
#include <vector>

namespace mock
{
	using namespace reshade::api;

	enum class Api { d3d11, d3d12, vulkan, opengl };
	inline const char *api_name(Api a) { return a == Api::d3d11 ? "Direct3D 11" : a == Api::d3d12 ? "Direct3D 12" : a == Api::opengl ? "OpenGL" : "Vulkan"; }

	struct Log
	{
		std::vector<std::string> errors;
		std::map<std::string, size_t> counts;   // repeated errors are counted, not listed again
		void error(const std::string &e)
		{
			if (counts[e]++ == 0)
				errors.push_back(e);
		}
	};

	// Direct3D 12 descriptor (one slot of a shader-visible heap).
	struct Descriptor
	{
		descriptor_type type = descriptor_type::sampler;
		uint64_t handle = 0;                        // view or sampler
		buffer_range cb = {};
		bool valid = false;
		bool operator==(const Descriptor &o) const
		{
			return valid == o.valid && type == o.type && handle == o.handle && cb.buffer.handle == o.cb.buffer.handle && cb.offset == o.cb.offset;
		}
	};

	class Device;

	// ---------------------------------------------------------------------------------------------------------------------------------
	class CommandList : public Stub_command_list
	{
	public:
		CommandList(Device &d, bool immediate) : immediate(immediate), _dev(d) {}
		device *get_device() override;
		void get_private_data(const uint8_t guid[16], uint64_t *data) const override
		{
			const auto it = _private.find(key(guid));
			*data = it == _private.end() ? 0 : it->second;
		}
		void set_private_data(const uint8_t guid[16], const uint64_t data) override { _private[key(guid)] = data; }

		void barrier(uint32_t count, const resource *resources, const resource_usage *old_states, const resource_usage *new_states) override;
		void bind_pipeline(pipeline_stage stages, pipeline p) override;
		void push_descriptors(shader_stage stages, pipeline_layout layout, uint32_t param, const descriptor_table_update &update) override;
		void bind_descriptor_tables2(shader_stage stages, pipeline_layout layout, uint32_t first, uint32_t count, const descriptor_table *tables, uint32_t, const uint32_t *) override;
		void dispatch(uint32_t x, uint32_t y, uint32_t z) override;
		void copy_texture_region(resource src, uint32_t, const subresource_box *, resource dst, uint32_t, const subresource_box *, filter_mode) override;
		void clear_unordered_access_view_float(resource_view uav, const float values[4], uint32_t, const rect *) override;
		void clear_unordered_access_view_uint(resource_view uav, const uint32_t values[4], uint32_t, const rect *) override;
		void copy_texture_to_buffer(resource src, uint32_t, const subresource_box *, resource dst, uint64_t offset, uint32_t, uint32_t) override;
		void generate_mipmaps(resource_view srv) override;
		void update_buffer_region(const void *data, resource dest, uint64_t offset, uint64_t size) override;
		void end_query(query_heap heap, query_type type, uint32_t index) override;
		void copy_query_heap_results(query_heap heap, query_type type, uint32_t first, uint32_t count, resource dest, uint64_t offset, uint32_t stride) override;

		// What ReShade's overlay does every frame on Direct3D 12: one transient descriptor for the font atlas (push_descriptors).
		void overlay_draw(resource_view font);
		// The effect's own pass reading the add-on's textures (bound by semantic).
		void effect_reads(const std::vector<resource_view> &views, const char *what);

		void reset_state();
		const bool immediate;
		uint32_t transient_this_frame = 0;

	private:
		static std::string key(const uint8_t guid[16]) { return std::string(reinterpret_cast<const char *>(guid), 16); }
		Device &_dev;
		std::unordered_map<std::string, uint64_t> _private;
		pipeline _pipeline = {};
		// Direct3D 12 root state
		pipeline_layout _root_sig = {};
		struct Root { int kind = 0; buffer_range cb = {}; uint64_t table = 0; };   // kind 1 = root CBV, 2 = table (heap index + 1)
		std::map<uint32_t, Root> _root;
		// Direct3D 11 compute slots
		buffer_range _cb[14] = {}; bool _cb_ok[14] = {};
		resource_view _srv[128] = {}, _uav[8] = {};
		sampler _smp[16] = {};
		// Vulkan push descriptors: (set, binding) -> descriptor
		std::map<std::pair<uint32_t, uint32_t>, Descriptor> _push;
		friend class Device;
	};

	// ---------------------------------------------------------------------------------------------------------------------------------
	class Queue : public Stub_command_queue
	{
	public:
		explicit Queue(Device &d);
		device *get_device() override;
		command_list *get_immediate_command_list() override { return &list; }
		void flush_immediate_command_list() const override {}
		void wait_idle() const override;
		uint64_t get_timestamp_frequency() const override { return 1000000000ull; }
		bool signal(fence target, uint64_t value) override;
		mutable CommandList list;
		Device &dev;
	};

	// ---------------------------------------------------------------------------------------------------------------------------------
	class Device : public Stub_device
	{
	public:
		static constexpr uint64_t kLatency = 2;                    // frames the GPU runs behind
		static constexpr uint32_t kStaticViews = 50000, kTransientViews = 2048, kStaticSamplers = 128, kTransientSamplers = 128;   // d3d12_impl_device.hpp

		explicit Device(Api api) : api_kind(api), view_heap(kStaticViews + kTransientViews), sampler_heap(kStaticSamplers + kTransientSamplers) {}

		Api api_kind;
		Log log;
		uint64_t frame = 0;
		uint32_t max_transient_per_frame = 0;
		std::map<std::string, uint32_t> outputs_of_entry;          // kernel entry -> number of outputs it writes (u0..)
		uint32_t dispatches = 0, dispatches_this_frame = 0;
		std::atomic<uint32_t> pipelines_created{ 0 };
		uint32_t fake_counts[2] = { 1234, 56 };   // what the "GPU" writes when the UI preview's counts are copied for reading back

		struct Res { resource_desc desc; resource_usage state; bool alive = true; std::vector<uint8_t> bytes; std::string name; bool written = false, read = false; };   // written/read: by a dispatch since its last barrier
		struct View { uint64_t res; resource_usage type; format fmt; bool alive = true; };
		struct Layout { std::vector<pipeline_layout_param> params; std::vector<std::vector<descriptor_range>> ranges; std::vector<descriptor_range> merged; bool alive = true; };
		struct Pipe { uint64_t layout; std::string entry; bool alive = true; std::vector<std::pair<uint32_t, uint32_t>> gl_units; };   // OpenGL: (t, s) per unit
		std::map<uint64_t, Res> res;
		std::map<uint64_t, View> views;
		std::map<uint64_t, Layout> layouts;
		std::map<uint64_t, Pipe> pipes;
		std::recursive_mutex pipes_mutex;          // pipelines may be created on another thread (as with ReShade on Direct3D and Vulkan)
		std::set<uint64_t> samplers;
		std::atomic<uint64_t> next{ 0x1000 };

		// Direct3D 12 shader-visible heaps (static part first, then the transient ring), as d3d12_descriptor_heap.hpp.
		std::vector<Descriptor> view_heap, sampler_heap;
		std::vector<std::pair<uint32_t, uint32_t>> free_static_views;   // (first, count)
		uint32_t static_views_used = 0, static_samplers_used = 0;
		uint64_t transient_view_tail = 0, transient_sampler_tail = 0;
		struct Table { bool sampler; uint32_t first, count; bool alive = true; };
		std::map<uint64_t, Table> tables;

		// Work the GPU has not run yet: checks to run when it does, and what it uses.
		struct Work { uint64_t frame; std::function<void()> at_execution; std::set<uint64_t> uses; std::string what; };
		std::vector<Work> recording;
		std::deque<Work> in_flight;

		// --- device interface
		device_api get_api() const override { return api_kind == Api::d3d11 ? device_api::d3d11 : api_kind == Api::d3d12 ? device_api::d3d12 : api_kind == Api::opengl ? device_api::opengl : device_api::vulkan; }
		bool check_capability(device_caps c) const override { return c == device_caps::compute_shader; }
		bool create_sampler(const sampler_desc &, sampler *out) override { out->handle = ++next; samplers.insert(out->handle); return true; }
		void destroy_sampler(sampler s) override { samplers.erase(s.handle); }
		bool create_resource(const resource_desc &desc, const subresource_data *, resource_usage initial_state, resource *out, void **) override
		{
			Res r; r.desc = desc; r.state = initial_state;
			if (desc.type == resource_type::buffer)
			{
				if ((desc.heap == memory_heap::upload) != (initial_state == resource_usage::cpu_access))
					log.error("buffer in the " + std::string(desc.heap == memory_heap::upload ? "upload" : "default") + " heap created in the wrong initial state");
				r.bytes.assign(static_cast<size_t>(desc.buffer.size), 0);
			}
			else if (desc.heap == memory_heap::readback)
			{
				if (initial_state != resource_usage::copy_dest) log.error("readback texture not created in the copy destination state");
				r.bytes.assign(static_cast<size_t>(desc.texture.width) * desc.texture.height * 4, 0);
			}
			out->handle = ++next;
			res[out->handle] = std::move(r);
			return true;
		}
		void destroy_resource(resource r) override
		{
			auto it = res.find(r.handle);
			if (it == res.end() || !it->second.alive) { log.error("destroy_resource of an unknown or destroyed resource"); return; }
			if (in_use(r.handle)) log.error("a resource was destroyed while the GPU may still use it");
			it->second.alive = false;
		}
		resource_desc get_resource_desc(resource r) const override { auto it = res.find(r.handle); return it == res.end() ? resource_desc{} : it->second.desc; }
		bool create_resource_view(resource r, resource_usage type, const resource_view_desc &desc, resource_view *out) override
		{
			auto it = res.find(r.handle);
			if (it == res.end() || !it->second.alive) { log.error("view of a missing resource"); return false; }
			if ((it->second.desc.usage & type) != type) log.error("view type the resource was not created for");
			out->handle = ++next;
			views[out->handle] = { r.handle, type, desc.format };
			return true;
		}
		void destroy_resource_view(resource_view v) override
		{
			auto it = views.find(v.handle);
			if (it == views.end() || !it->second.alive) { log.error("destroy_resource_view of an unknown or destroyed view"); return; }
			if (in_use(v.handle)) log.error("a view was destroyed while the GPU may still use it");
			it->second.alive = false;
		}
		resource get_resource_from_view(resource_view v) const override { auto it = views.find(v.handle); return { it == views.end() ? 0 : it->second.res }; }
		bool map_buffer_region(resource r, uint64_t offset, uint64_t size, map_access, void **out) override
		{
			auto it = res.find(r.handle);
			if (it == res.end() || (it->second.desc.heap != memory_heap::upload && it->second.desc.heap != memory_heap::readback)) { log.error("map_buffer_region of a buffer the CPU cannot map"); return false; }
			if (offset + size > it->second.bytes.size()) { log.error("map_buffer_region past the end of the buffer"); return false; }
			*out = it->second.bytes.data() + offset;
			return true;
		}
		void unmap_buffer_region(resource) override {}
		bool map_texture_region(resource r, uint32_t subresource, const subresource_box *box, map_access, subresource_data *out) override
		{
			auto it = res.find(r.handle);
			if (it == res.end() || it->second.desc.heap != memory_heap::readback || subresource != 0 || box != nullptr) { log.error("map_texture_region of a texture the CPU cannot map"); return false; }
			if (api_kind != Api::d3d11) log.error("map_texture_region is only expected on Direct3D 11 (readback goes through a buffer elsewhere)");
			out->data = it->second.bytes.data();
			out->row_pitch = it->second.desc.texture.width * 4;
			out->slice_pitch = out->row_pitch * it->second.desc.texture.height;
			return true;
		}
		void unmap_texture_region(resource, uint32_t) override {}
		bool create_pipeline_layout(uint32_t count, const pipeline_layout_param *params, pipeline_layout *out) override;
		void destroy_pipeline_layout(pipeline_layout l) override { layouts[l.handle].alive = false; }
		bool create_pipeline(pipeline_layout layout, uint32_t count, const pipeline_subobject *subs, pipeline *out) override
		{
			const std::lock_guard<std::recursive_mutex> lock(pipes_mutex);
			std::string entry;
			for (uint32_t i = 0; i < count; ++i)
				if (subs[i].type == pipeline_subobject_type::compute_shader)
					entry = static_cast<const char *>(static_cast<const shader_desc *>(subs[i].data)->code);
				else
					return true;                                       // a game pipeline (the tracker test): not checked
			if (!layouts.count(layout.handle)) { log.error("pipeline with an unknown layout"); return false; }
			// OpenGL kernels start with their texture unit list ("// CRCGI-GL-UNITS u:t:s ..."), then the code (here: the entry name).
			std::vector<std::pair<uint32_t, uint32_t>> gl_units;
			if (entry.rfind("// CRCGI-GL-UNITS", 0) == 0)
			{
				if (api_kind != Api::opengl) log.error("an OpenGL kernel on another API");
				const size_t nl = entry.find('\n');
				std::istringstream units(entry.substr(17, nl - 17));
				std::string u;
				while (units >> u)
				{
					uint32_t a = 0, b = 0, c = 0;
					std::sscanf(u.c_str(), "%u:%u:%u", &a, &b, &c);
					if (a != gl_units.size()) log.error("OpenGL kernel units not numbered 0, 1, 2 ...");
					gl_units.push_back({ b, c });
				}
				entry = entry.substr(nl + 1);
			}
			else if (api_kind == Api::opengl)
				log.error("an OpenGL kernel without its texture unit list");
			++pipelines_created;
			out->handle = ++next;
			pipes[out->handle] = { layout.handle, entry, true, gl_units };
			return true;
		}
		void destroy_pipeline(pipeline p) override
		{
			const std::lock_guard<std::recursive_mutex> lock(pipes_mutex);
			if (pipes.count(p.handle)) { if (in_use(p.handle)) log.error("a pipeline was destroyed while the GPU may still use it"); pipes[p.handle].alive = false; }
		}
		bool allocate_descriptor_tables(uint32_t count, pipeline_layout layout, uint32_t param, descriptor_table *out) override;
		void free_descriptor_tables(uint32_t count, const descriptor_table *t) override;
		void update_descriptor_tables(uint32_t count, const descriptor_table_update *updates) override;
		// Timestamps: written when the GPU runs the query (kLatency frames later), readable only after that (like ReShade's fences).
		bool create_fence(uint64_t value, fence_flags, fence *out, void **) override
		{
			out->handle = ++next;
			fences[out->handle] = value;
			return true;
		}
		void destroy_fence(fence f) override { fences.erase(f.handle); }
		uint64_t get_completed_fence_value(fence f) const override { return fences.at(f.handle); }
		std::map<uint64_t, uint64_t> fences;

		struct Query { uint64_t value = 0; bool ready = false; };
		std::map<uint64_t, std::vector<Query>> queries;
		uint64_t gpu_clock = 0;
		bool create_query_heap(query_type type, uint32_t count, query_heap *out) override
		{
			if (type != query_type::timestamp) return false;
			out->handle = ++next;
			queries[out->handle].resize(count);
			return true;
		}
		void destroy_query_heap(query_heap) override {}
		bool get_query_heap_results(query_heap heap, query_type, uint32_t first, uint32_t count, void *results, uint32_t stride) override
		{
			if (api_kind == Api::d3d12)
				return false;  // Explicit D3D12 lists do not resolve through ReShade's query readback.
			auto &q = queries[heap.handle];
			if (first + count > q.size()) { log.error("query results past the end of the heap"); return false; }
			for (uint32_t i = 0; i < count; ++i) if (!q[first + i].ready) return false;
			for (uint32_t i = 0; i < count; ++i) std::memcpy(static_cast<uint8_t *>(results) + i * stride, &q[first + i].value, 8);
			return true;
		}

		// --- helpers
		bool in_use(uint64_t h) const
		{
			for (const Work &w : recording) if (w.uses.count(h)) return true;
			for (const Work &w : in_flight) if (w.uses.count(h)) return true;
			return false;
		}
		void record(std::function<void()> at_execution, std::set<uint64_t> uses, std::string what)
		{
			recording.push_back({ frame, std::move(at_execution), std::move(uses), std::move(what) });
		}
		// End of a frame: submit what was recorded and run (on the "GPU") whatever is kLatency frames old.
		void end_frame(std::vector<CommandList *> lists)
		{
			for (Work &w : recording) in_flight.push_back(std::move(w));
			recording.clear();
			while (!in_flight.empty() && in_flight.front().frame + kLatency <= frame)
			{
				gpu_clock += 10000;
				if (in_flight.front().at_execution) in_flight.front().at_execution();
				in_flight.pop_front();
			}
			for (CommandList *l : lists)
			{
				max_transient_per_frame = std::max(max_transient_per_frame, l->transient_this_frame);
				l->transient_this_frame = 0;
			}
			dispatches_this_frame = 0;
			++frame;
		}
		void execute_all()
		{
			for (Work &w : recording) in_flight.push_back(std::move(w));
			recording.clear();
			for (Work &w : in_flight) { gpu_clock += 10000; if (w.at_execution) w.at_execution(); }
			in_flight.clear();
		}
		const View *view(uint64_t h) const { auto it = views.find(h); return it == views.end() ? nullptr : &it->second; }
		Res *resource_of(uint64_t view_handle) { const View *v = view(view_handle); return v ? &res[v->res] : nullptr; }
		std::string name_of_view(uint64_t h) { const View *v = view(h); return v && !res[v->res].name.empty() ? res[v->res].name : "a texture"; }

		// D3D12 transient ring (descriptor_heap_gpu::allocate_transient).
		uint32_t allocate_transient(bool sampler, uint32_t count)
		{
			const uint32_t size = sampler ? kTransientSamplers : kTransientViews;
			uint64_t &tail = sampler ? transient_sampler_tail : transient_view_tail;
			uint64_t index = tail % size;
			if (index + count > size) { tail += size - index; index = 0; }
			tail += count;
			return (sampler ? kStaticSamplers : kStaticViews) + static_cast<uint32_t>(index);
		}
	};

	// ---------------------------------------------------------------------------------------------------------------------------------
	inline device *CommandList::get_device() { return &_dev; }
	inline bool Queue::signal(fence target, uint64_t value)
	{
		Device *device = &dev;
		dev.record([device, target, value]() { device->fences.at(target.handle) = value; }, {}, "queue signal");
		return true;
	}

	inline Queue::Queue(Device &d) : list(d, true), dev(d) {}
	inline device *Queue::get_device() { return &dev; }
	inline void Queue::wait_idle() const { dev.execute_all(); }

	inline bool Device::create_pipeline_layout(uint32_t count, const pipeline_layout_param *params, pipeline_layout *out)
	{
		Layout l;
		for (uint32_t i = 0; i < count; ++i)
		{
			const pipeline_layout_param &p = params[i];
			l.params.push_back(p);
			std::vector<descriptor_range> r;
			if (p.type == pipeline_layout_param_type::push_descriptors)
				r.push_back(p.push_descriptors);
			else if (p.type == pipeline_layout_param_type::descriptor_table || p.type == pipeline_layout_param_type::push_descriptors_with_ranges)
				r.assign(p.descriptor_table.ranges, p.descriptor_table.ranges + p.descriptor_table.count);
			else
			{
				log.error("unexpected pipeline layout parameter type");
				return false;
			}
			if (api_kind == Api::d3d11)
			{
				// d3d11_impl_device.cpp: the ranges of one parameter are merged; they must have one type and follow each other.
				descriptor_range m = r[0];
				for (size_t k = 1; k < r.size(); ++k)
				{
					if (r[k].type != m.type)
					{
						log.error("Direct3D 11: create_pipeline_layout fails (parameter " + std::to_string(i) + " mixes descriptor types)");
						return false;
					}
					m.count = r[k].binding - m.binding + r[k].count;
				}
				l.merged.push_back(m);
			}
			if (api_kind == Api::d3d12)
			{
				// d3d12_impl_device.cpp: a table cannot mix samplers with views; at most 255 descriptors per allocated table.
				for (const descriptor_range &x : r)
					if ((x.type == descriptor_type::sampler) != (r[0].type == descriptor_type::sampler))
					{
						log.error("Direct3D 12: create_pipeline_layout fails (samplers and views in one parameter)");
						return false;
					}
			}
			l.ranges.push_back(std::move(r));
		}
		out->handle = ++next;
		layouts[out->handle] = std::move(l);
		return true;
	}

	inline bool Device::allocate_descriptor_tables(uint32_t count, pipeline_layout layout, uint32_t param, descriptor_table *out)
	{
		if (api_kind != Api::d3d12)
		{
			log.error("descriptor tables are only expected on Direct3D 12");
			return false;
		}
		const Layout &l = layouts[layout.handle];
		if (param >= l.params.size() || l.params[param].type != pipeline_layout_param_type::descriptor_table)
		{
			log.error("Direct3D 12: allocate_descriptor_tables on a parameter that is not a table");
			return false;
		}
		uint32_t total = 0;
		for (const descriptor_range &r : l.ranges[param])
			total = std::max(total, r.binding + r.count);
		if (total == 0 || total > 0xFF)
		{
			log.error("Direct3D 12: allocate_descriptor_tables fails (table of " + std::to_string(total) + " descriptors, at most 255)");
			return false;
		}
		const bool smp = l.ranges[param][0].type == descriptor_type::sampler;
		for (uint32_t i = 0; i < count; ++i)
		{
			uint32_t first = UINT32_MAX;
			if (!smp)
			{
				for (auto it = free_static_views.begin(); it != free_static_views.end(); ++it)
					if (it->second >= total) { first = it->first; it->first += total; it->second -= total; if (it->second == 0) free_static_views.erase(it); break; }
				if (first == UINT32_MAX)
				{
					if (static_views_used + total > kStaticViews) { log.error("Direct3D 12: the static view heap is full"); return false; }
					first = static_views_used; static_views_used += total;
				}
			}
			else
			{
				if (static_samplers_used + total > kStaticSamplers) { log.error("Direct3D 12: the static sampler heap is full"); return false; }
				first = static_samplers_used; static_samplers_used += total;
			}
			out[i].handle = ++next;
			tables[out[i].handle] = { smp, first, total };
			auto &heap = smp ? sampler_heap : view_heap;
			for (uint32_t k = 0; k < total; ++k) heap[first + k] = Descriptor{};   // stale contents are not descriptors the add-on wrote
		}
		return true;
	}

	inline void Device::free_descriptor_tables(uint32_t count, const descriptor_table *t)
	{
		for (uint32_t i = 0; i < count; ++i)
		{
			auto it = tables.find(t[i].handle);
			if (it == tables.end() || !it->second.alive) { log.error("free of an unknown or freed descriptor table"); continue; }
			if (in_use(t[i].handle)) log.error("a descriptor table was freed while the GPU may still use it");
			it->second.alive = false;
			if (!it->second.sampler) free_static_views.push_back({ it->second.first, it->second.count });
			auto &heap = it->second.sampler ? sampler_heap : view_heap;
			for (uint32_t k = 0; k < it->second.count; ++k) heap[it->second.first + k].handle = 0xDEAD;   // reused by someone else
		}
	}

	inline void Device::update_descriptor_tables(uint32_t count, const descriptor_table_update *updates)
	{
		for (uint32_t i = 0; i < count; ++i)
		{
			const descriptor_table_update &u = updates[i];
			auto it = tables.find(u.table.handle);
			if (it == tables.end() || !it->second.alive) { log.error("update of an unknown or freed descriptor table"); continue; }
			if (u.binding + u.count > it->second.count) { log.error("update_descriptor_tables past the end of the table"); continue; }
			if (in_use(u.table.handle)) log.error("a descriptor table was rewritten while the GPU may still read it");
			auto &heap = it->second.sampler ? sampler_heap : view_heap;
			for (uint32_t k = 0; k < u.count; ++k)
			{
				Descriptor d; d.type = u.type; d.valid = true;
				if (u.type == descriptor_type::sampler) d.handle = static_cast<const sampler *>(u.descriptors)[k].handle;
				else if (u.type == descriptor_type::constant_buffer) d.cb = static_cast<const buffer_range *>(u.descriptors)[k];
				else d.handle = static_cast<const resource_view *>(u.descriptors)[k].handle;
				heap[it->second.first + u.binding + k] = d;
			}
		}
	}

	// ---------------------------------------------------------------------------------------------------------------------------------
	inline void CommandList::reset_state()
	{
		_pipeline = {}; _root_sig = {}; _root.clear(); _push.clear();
	}

	inline void CommandList::barrier(uint32_t count, const resource *resources, const resource_usage *old_states, const resource_usage *new_states)
	{
		for (uint32_t i = 0; i < count; ++i)
		{
			auto it = _dev.res.find(resources[i].handle);
			if (it == _dev.res.end() || !it->second.alive) { _dev.log.error("barrier on a missing or destroyed resource"); continue; }
			if (it->second.state != old_states[i])
				_dev.log.error("barrier from state " + std::to_string(static_cast<uint32_t>(old_states[i])) + " on " +
					(it->second.name.empty() ? std::string("a resource") : it->second.name) + " that is in state " + std::to_string(static_cast<uint32_t>(it->second.state)));
			it->second.state = new_states[i];
			it->second.written = it->second.read = false;
		}
	}

	inline void CommandList::bind_pipeline(pipeline_stage, pipeline p)
	{
		const std::lock_guard<std::recursive_mutex> lock(_dev.pipes_mutex);
		auto it = _dev.pipes.find(p.handle);
		if (it == _dev.pipes.end() || !it->second.alive) { _pipeline = {}; return; }   // a game pipeline
		_pipeline = p;
	}

	inline void CommandList::push_descriptors(shader_stage stages, pipeline_layout layout, uint32_t param, const descriptor_table_update &u)
	{
		Device::Layout &l = _dev.layouts[layout.handle];
		if (param >= l.params.size()) { _dev.log.error("push_descriptors on a parameter the layout does not have"); return; }
		switch (_dev.api_kind)
		{
		case Api::d3d12:
		{
			// d3d12_impl_command_list.cpp push_descriptors
			if (_root_sig.handle != layout.handle) { _root_sig = layout; _root.clear(); }   // a new root signature resets every root argument
			if (u.binding == 0 && u.count == 1 && u.type == descriptor_type::constant_buffer)
			{
				const pipeline_layout_param &p = l.params[param];
				if (p.type != pipeline_layout_param_type::push_descriptors) _dev.log.error("Direct3D 12: a root constant buffer pushed to a table parameter");
				Root r; r.kind = 1; r.cb = *static_cast<const buffer_range *>(u.descriptors);
				_root[param] = r;
				return;
			}
			if (u.type == descriptor_type::constant_buffer)
			{
				// CreateConstantBufferView: the size must be a multiple of 256.
				for (uint32_t k = 0; k < u.count; ++k)
				{
					const buffer_range &b = static_cast<const buffer_range *>(u.descriptors)[k];
					if (b.size == UINT64_MAX ? false : (b.size % 256) != 0)
						_dev.log.error("Direct3D 12: a constant buffer view of " + std::to_string(b.size) + " bytes (must be a multiple of 256)");
				}
			}
			const bool smp = u.type == descriptor_type::sampler;
			const uint32_t base = _dev.allocate_transient(smp, u.binding + u.count);
			transient_this_frame += u.binding + u.count;
			auto &heap = smp ? _dev.sampler_heap : _dev.view_heap;
			for (uint32_t k = 0; k < u.count; ++k)
			{
				Descriptor d; d.type = u.type; d.valid = true;
				if (smp) d.handle = static_cast<const sampler *>(u.descriptors)[k].handle;
				else if (u.type == descriptor_type::constant_buffer) d.cb = static_cast<const buffer_range *>(u.descriptors)[k];
				else d.handle = static_cast<const resource_view *>(u.descriptors)[k].handle;
				heap[base + u.binding + k] = d;
			}
			// the slots below 'binding' are whatever an earlier allocation left there
			Root r; r.kind = 2; r.table = (static_cast<uint64_t>(smp) << 32) | (base + 1);
			_root[param] = r;
			break;
		}
		case Api::d3d11:
		{
			// d3d11_impl_device_context.cpp push_descriptors: slot = binding - range.binding + register
			const descriptor_range &m = l.merged[param];
			const uint32_t first = u.binding - m.binding + m.dx_register_index;
			(void)stages;
			for (uint32_t k = 0; k < u.count; ++k)
			{
				const uint32_t slot = first + k;
				switch (u.type)
				{
				case descriptor_type::constant_buffer:
				{
					if (slot >= 14) { _dev.log.error("Direct3D 11: constant buffer slot past b13"); break; }
					const buffer_range &b = static_cast<const buffer_range *>(u.descriptors)[k];
					_cb[slot] = b;
					// CSSetConstantBuffers1: offset and size in 16-constant (256-byte) steps; anything else fails to bind.
					_cb_ok[slot] = b.size == UINT64_MAX || ((b.size % 256) == 0 && (b.offset % 256) == 0);
					if (!_cb_ok[slot]) _dev.log.error("Direct3D 11: constant buffer range of " + std::to_string(b.size) + " bytes does not bind (multiples of 256 only)");
					break;
				}
				case descriptor_type::sampler:
					if (slot >= 16) { _dev.log.error("Direct3D 11: sampler slot past s15"); break; }
					_smp[slot] = static_cast<const sampler *>(u.descriptors)[k];
					break;
				case descriptor_type::shader_resource_view:
				{
					if (slot >= 128) { _dev.log.error("Direct3D 11: shader resource slot past t127"); break; }
					resource_view v = static_cast<const resource_view *>(u.descriptors)[k];
					// a resource bound as an output cannot be read: Direct3D 11 binds null instead
					if (v.handle) for (resource_view o : _uav) if (o.handle && _dev.get_resource_from_view(o).handle == _dev.get_resource_from_view(v).handle) v = {};
					_srv[slot] = v;
					break;
				}
				case descriptor_type::unordered_access_view:
				{
					if (slot >= 8) { _dev.log.error("Direct3D 11: output slot u" + std::to_string(slot) + " does not exist (u0..u7)"); break; }
					const resource_view v = static_cast<const resource_view *>(u.descriptors)[k];
					// binding an output unbinds every read of the same resource
					if (v.handle) for (resource_view &s : _srv) if (s.handle && _dev.get_resource_from_view(s).handle == _dev.get_resource_from_view(v).handle) s = {};
					_uav[slot] = v;
					break;
				}
				default:
					_dev.log.error("Direct3D 11: unexpected descriptor type");
				}
			}
			break;
		}
		case Api::opengl:
		{
			// opengl_impl_command_list.cpp push_descriptors: binding = unit / image unit / uniform buffer index; a sampler with a
			// view binds both on one texture unit. Kept as (param, binding); units' samplers under param 3.
			if (l.ranges[param].empty()) { _dev.log.error("OpenGL: push to a parameter without ranges"); return; }
			const descriptor_range &m = l.ranges[param][0];                // the add-on gives each parameter one range
			if (m.type != u.type) _dev.log.error("OpenGL: push of a descriptor type the layout parameter does not have");
			if (u.binding + u.count > m.binding + m.count) _dev.log.error("OpenGL: push past the layout parameter's bindings");
			for (uint32_t k = 0; k < u.count; ++k)
			{
				Descriptor d; d.type = u.type; d.valid = true;
				if (u.type == descriptor_type::sampler_with_resource_view)
				{
					const sampler_with_resource_view &sv = static_cast<const sampler_with_resource_view *>(u.descriptors)[k];
					d.type = descriptor_type::shader_resource_view; d.handle = sv.view.handle; d.valid = sv.view.handle != 0;
					Descriptor s; s.type = descriptor_type::sampler; s.handle = sv.sampler.handle; s.valid = sv.sampler.handle != 0;
					_push[{ 3, u.binding + k }] = s;
				}
				else if (u.type == descriptor_type::constant_buffer) d.cb = static_cast<const buffer_range *>(u.descriptors)[k];
				else d.handle = static_cast<const resource_view *>(u.descriptors)[k].handle;
				_push[{ param, u.binding + k }] = d;
			}
			break;
		}
		case Api::vulkan:
		{
			// vulkan_impl_command_list.cpp push_descriptors: vkCmdPushDescriptorSetKHR, one write per binding range (others keep their values)
			bool found = false;
			for (const descriptor_range &r : l.ranges[param])
				if (u.binding >= r.binding && u.binding + u.count <= r.binding + r.count && r.type == u.type) found = true;
			if (!found) _dev.log.error("Vulkan: push to bindings the set layout does not have with that type");
			for (uint32_t k = 0; k < u.count; ++k)
			{
				Descriptor d; d.type = u.type; d.valid = true;
				if (u.type == descriptor_type::sampler) d.handle = static_cast<const sampler *>(u.descriptors)[k].handle;
				else if (u.type == descriptor_type::constant_buffer) d.cb = static_cast<const buffer_range *>(u.descriptors)[k];
				else d.handle = static_cast<const resource_view *>(u.descriptors)[k].handle;
				_push[{ param, u.binding + k }] = d;
			}
			break;
		}
		}
	}

	inline void CommandList::bind_descriptor_tables2(shader_stage, pipeline_layout layout, uint32_t first, uint32_t count, const descriptor_table *t, uint32_t, const uint32_t *)
	{
		if (_dev.api_kind != Api::d3d12) { _dev.log.error("bind_descriptor_tables is only expected on Direct3D 12"); return; }
		if (_root_sig.handle != layout.handle) { _root_sig = layout; _root.clear(); }
		for (uint32_t i = 0; i < count; ++i)
		{
			auto it = _dev.tables.find(t[i].handle);
			if (it == _dev.tables.end() || !it->second.alive) { _dev.log.error("Direct3D 12: binding a missing or freed descriptor table"); continue; }
			Root r; r.kind = 2; r.table = (static_cast<uint64_t>(it->second.sampler) << 32) | (it->second.first + 1);
			_root[first + i] = r;
		}
	}

	inline void CommandList::dispatch(uint32_t, uint32_t, uint32_t)
	{
		++_dev.dispatches; ++_dev.dispatches_this_frame;
		const std::lock_guard<std::recursive_mutex> lock(_dev.pipes_mutex);
		auto pit = _dev.pipes.find(_pipeline.handle);
		if (pit == _dev.pipes.end()) { _dev.log.error("dispatch without a compute pipeline"); return; }
		const Device::Layout &l = _dev.layouts[pit->second.layout];
		const std::string &entry = pit->second.entry;
		const auto oit = _dev.outputs_of_entry.find(entry);
		const uint32_t outputs = oit == _dev.outputs_of_entry.end() ? 1 : oit->second;
		const std::string where = "dispatch of " + entry + ": ";

		// What the kernel reads and writes, as (descriptor, expected type, register name).
		struct Use { Descriptor d; descriptor_type want; std::string reg; uint64_t heap_slot = UINT64_MAX; bool sampler_heap = false; };
		std::vector<Use> uses;
		auto add_views = [&](const Descriptor *srv, const Descriptor *uav, const Descriptor *cb, const Descriptor *smp, std::function<uint64_t(int, uint32_t)> slot_of) {
			for (uint32_t i = 0; i < 2; ++i) uses.push_back({ cb[i], descriptor_type::constant_buffer, "b" + std::to_string(i), slot_of ? slot_of(0, i) : UINT64_MAX });
			for (uint32_t i = 0; i < 128; ++i) uses.push_back({ srv[i], descriptor_type::shader_resource_view, "t" + std::to_string(i), slot_of ? slot_of(1, i) : UINT64_MAX });
			for (uint32_t i = 0; i < outputs; ++i) uses.push_back({ uav[i], descriptor_type::unordered_access_view, "u" + std::to_string(i), slot_of ? slot_of(2, i) : UINT64_MAX });
			for (uint32_t i = 0; i < 3; ++i) uses.push_back({ smp[i], descriptor_type::sampler, "s" + std::to_string(i), slot_of ? slot_of(3, i) : UINT64_MAX, true });
		};
		Descriptor cb[2], srv[128], uav[8], smp[3];
		if (_dev.api_kind == Api::d3d12)
		{
			if (_root_sig.handle != pit->second.layout) { _dev.log.error(where + "the root signature is not the pipeline's"); return; }
			// Map each register to its root argument: root CBV, or (table, offset of the register's range + index).
			std::vector<std::pair<int, uint64_t>> where_of[4];   // per class: (root kind, heap slot or cb) unused; resolved below
			auto resolve = [&](descriptor_type type, uint32_t reg, Descriptor &out, uint64_t &slot, bool &smp_heap) {
				for (uint32_t p = 0; p < l.ranges.size(); ++p)
					for (const descriptor_range &r : l.ranges[p])
					{
						const bool same = r.type == type || (type == descriptor_type::shader_resource_view && r.type == descriptor_type::shader_resource_view);
						if (!same || reg < r.dx_register_index || reg >= r.dx_register_index + r.count) continue;
						const auto rit = _root.find(p);
						if (rit == _root.end()) { out = {}; return; }
						if (rit->second.kind == 1) { out.valid = true; out.type = descriptor_type::constant_buffer; out.cb = rit->second.cb; return; }
						smp_heap = (rit->second.table >> 32) != 0;
						slot = (rit->second.table & 0xFFFFFFFF) - 1 + r.binding + (reg - r.dx_register_index);
						out = (smp_heap ? _dev.sampler_heap : _dev.view_heap)[slot];
						return;
					}
				out = {};
			};
			auto add = [&](descriptor_type t, uint32_t reg, const std::string &name) {
				Use u; u.want = t; u.reg = name;
				resolve(t, reg, u.d, u.heap_slot, u.sampler_heap);
				uses.push_back(u);
			};
			for (uint32_t i = 0; i < 2; ++i) add(descriptor_type::constant_buffer, i, "b" + std::to_string(i));
			for (uint32_t i = 0; i < 128; ++i) add(descriptor_type::shader_resource_view, i, "t" + std::to_string(i));
			for (uint32_t i = 0; i < outputs; ++i) add(descriptor_type::unordered_access_view, i, "u" + std::to_string(i));
			for (uint32_t i = 0; i < 3; ++i) add(descriptor_type::sampler, i, "s" + std::to_string(i));
		}
		else if (_dev.api_kind == Api::d3d11)
		{
			for (uint32_t i = 0; i < 2; ++i) { cb[i].valid = _cb_ok[i] && _cb[i].buffer.handle; cb[i].type = descriptor_type::constant_buffer; cb[i].cb = _cb[i]; }
			for (uint32_t i = 0; i < 128; ++i) { srv[i].valid = _srv[i].handle != 0; srv[i].type = descriptor_type::shader_resource_view; srv[i].handle = _srv[i].handle; }
			for (uint32_t i = 0; i < 8; ++i) { uav[i].valid = _uav[i].handle != 0; uav[i].type = descriptor_type::unordered_access_view; uav[i].handle = _uav[i].handle; }
			for (uint32_t i = 0; i < 3; ++i) { smp[i].valid = _smp[i].handle != 0; smp[i].type = descriptor_type::sampler; smp[i].handle = _smp[i].handle; }
			add_views(srv, uav, cb, smp, nullptr);
		}
		else if (_dev.api_kind == Api::opengl)
		{
			// only what the kernel's units name: unit k must hold t<reg> (a view) and a sampler
			auto get = [&](uint32_t param, uint32_t binding) { auto it = _push.find({ param, binding }); return it == _push.end() ? Descriptor{} : it->second; };
			for (uint32_t i = 0; i < 2; ++i) uses.push_back({ get(0, i), descriptor_type::constant_buffer, "uniform buffer " + std::to_string(i) });
			const auto &units = pit->second.gl_units;
			for (uint32_t k = 0; k < units.size(); ++k)
			{
				const std::string reg = "unit " + std::to_string(k) + " (t" + std::to_string(units[k].first) + ")";
				uses.push_back({ get(1, k), descriptor_type::shader_resource_view, reg });
				uses.push_back({ get(3, k), descriptor_type::sampler, reg + " sampler", UINT64_MAX, true });
			}
			for (uint32_t i = 0; i < outputs; ++i) uses.push_back({ get(2, i), descriptor_type::unordered_access_view, "image unit " + std::to_string(i) });
		}
		else
		{
			auto get = [&](uint32_t set, uint32_t binding) { auto it = _push.find({ set, binding }); return it == _push.end() ? Descriptor{} : it->second; };
			for (uint32_t i = 0; i < 2; ++i) cb[i] = get(0, i);
			for (uint32_t i = 0; i < 128; ++i) srv[i] = get(0, 8 + i);
			for (uint32_t i = 0; i < 8; ++i) uav[i] = get(0, 136 + i);
			for (uint32_t i = 0; i < 3; ++i) smp[i] = get(1, i);
			add_views(srv, uav, cb, smp, nullptr);
		}

		// Record-time checks: present, right type, alive, in the right state; nothing read and written at once.
		std::set<uint64_t> read_res, written_res, used_handles;
		used_handles.insert(_pipeline.handle);
		for (Use &u : uses)
		{
			if (!u.d.valid) { _dev.log.error(where + u.reg + " has no descriptor (" + api_name(_dev.api_kind) + ")"); continue; }
			if (u.d.type != u.want) { _dev.log.error(where + u.reg + " holds a descriptor of another type"); continue; }
			if (u.want == descriptor_type::constant_buffer)
			{
				auto it = _dev.res.find(u.d.cb.buffer.handle);
				if (it == _dev.res.end() || !it->second.alive) { _dev.log.error(where + u.reg + ": missing or destroyed buffer"); continue; }
				if (_dev.api_kind == Api::d3d12 && (u.d.cb.offset % 256) != 0) _dev.log.error(where + u.reg + ": root constant buffer address not 256-byte aligned");
				if (it->second.desc.heap != memory_heap::upload && it->second.state != resource_usage::constant_buffer) _dev.log.error(where + u.reg + ": constant buffer not in the constant buffer state");
				used_handles.insert(u.d.cb.buffer.handle);
				continue;
			}
			if (u.want == descriptor_type::sampler)
			{
				if (!_dev.samplers.count(u.d.handle)) _dev.log.error(where + u.reg + ": missing or destroyed sampler");
				continue;
			}
			const Device::View *v = _dev.view(u.d.handle);
			if (v == nullptr || !v->alive) { _dev.log.error(where + u.reg + ": missing or destroyed view"); continue; }
			Device::Res &r = _dev.res[v->res];
			if (!r.alive) { _dev.log.error(where + u.reg + ": view of a destroyed resource"); continue; }
			const resource_usage want = u.want == descriptor_type::shader_resource_view ? resource_usage::shader_resource : resource_usage::unordered_access;
			if (v->type != want) { _dev.log.error(where + u.reg + ": view of the wrong kind"); continue; }
			if (_dev.api_kind != Api::d3d11 && r.state != want)
				_dev.log.error(where + u.reg + " (" + _dev.name_of_view(u.d.handle) + ") is in state " + std::to_string(static_cast<uint32_t>(r.state)) + ", not " + std::to_string(static_cast<uint32_t>(want)));
			(u.want == descriptor_type::shader_resource_view ? read_res : written_res).insert(v->res);
			used_handles.insert(u.d.handle);
			used_handles.insert(v->res);
		}
		for (uint64_t w : written_res)
			if (read_res.count(w) && _dev.res[w].name != "placeholder") _dev.log.error(where + "a texture is read and written by the same dispatch");
		// Hazards between dispatches: what one wrote may only be read or written by a later one after a barrier on it, and what one
		// read may only be written after one (Direct3D 11 orders dispatches itself).
		if (_dev.api_kind != Api::d3d11)
		{
			for (uint64_t r : read_res)
				if (_dev.res[r].written && _dev.res[r].name != "placeholder")
					_dev.log.error(where + "reads " + (_dev.res[r].name.empty() ? std::string("a texture") : _dev.res[r].name) + " written by an earlier dispatch without a barrier between");
			for (uint64_t w : written_res)
				if ((_dev.res[w].written || _dev.res[w].read) && _dev.res[w].name != "placeholder")
					_dev.log.error(where + "writes " + (_dev.res[w].name.empty() ? std::string("a texture") : _dev.res[w].name) + " used by an earlier dispatch without a barrier between");
			for (uint64_t r : read_res)
				_dev.res[r].read = true;
			for (uint64_t w : written_res)
				_dev.res[w].written = true;
		}

		// Execution-time check: the GPU reads the descriptors (and root constant data) only now; they must still be what was bound.
		struct Snap { uint64_t slot; bool smp; Descriptor d; std::string reg; };
		std::vector<Snap> snaps;
		std::vector<std::pair<uint64_t, std::vector<uint8_t>>> cb_bytes;
		for (const Use &u : uses)
		{
			if (u.heap_slot != UINT64_MAX) snaps.push_back({ u.heap_slot, u.sampler_heap, u.d, u.reg });
			if (u.d.valid && u.want == descriptor_type::constant_buffer)
			{
				auto &b = _dev.res[u.d.cb.buffer.handle];
				if (b.desc.heap == memory_heap::upload)
				{
					const auto begin = b.bytes.begin() + static_cast<std::ptrdiff_t>(u.d.cb.offset);
					cb_bytes.push_back({ u.d.cb.buffer.handle * 0x10000 + u.d.cb.offset, std::vector<uint8_t>(begin, begin + 256) });
				}
			}
		}
		// tables in use: freeing or rewriting them before the GPU ran this is an error
		for (const auto &[p, r] : _root)
			if (r.kind == 2)
				for (const auto &[h, t] : _dev.tables)
					if (t.alive && t.first == (r.table & 0xFFFFFFFF) - 1 && t.sampler == ((r.table >> 32) != 0)) used_handles.insert(h);
		Device *dev = &_dev;
		const std::string label = entry;
		_dev.record([dev, snaps, cb_bytes, label]() {
			for (const Snap &s : snaps)
				if (!((s.smp ? dev->sampler_heap : dev->view_heap)[s.slot] == s.d))
					dev->log.error("GPU, dispatch of " + label + ": the descriptor of " + s.reg + " was overwritten before the GPU read it");
			for (const auto &[k, bytes] : cb_bytes)
			{
				auto &b = dev->res[k / 0x10000];
				if (std::memcmp(b.bytes.data() + (k % 0x10000), bytes.data(), bytes.size()) != 0)
					dev->log.error("GPU, dispatch of " + label + ": constants were overwritten before the GPU read them");
			}
		}, used_handles, "dispatch " + entry);
	}

	inline void CommandList::end_query(query_heap heap, query_type type, uint32_t index)
	{
		if (type != query_type::timestamp) { _dev.log.error("unexpected query type"); return; }
		auto &q = _dev.queries[heap.handle];
		if (index >= q.size()) { _dev.log.error("timestamp query index past the end of the heap"); return; }
		q[index].ready = false;
		Device *dev = &_dev;
		const uint64_t h = heap.handle;
		// each recorded command advances the GPU clock by 10 us when it runs; a timestamp reads the clock then
		_dev.record([dev, h, index]() { auto &e = dev->queries[h][index]; e.value = dev->gpu_clock; e.ready = true; }, {}, "timestamp");
	}

	inline void CommandList::copy_query_heap_results(query_heap heap, query_type, uint32_t first, uint32_t count,
		resource dest, uint64_t offset, uint32_t stride)
	{
		Device *dev = &_dev;
		_dev.record([dev, heap, first, count, dest, offset, stride]() {
			auto &dst = dev->res.at(dest.handle);
			const auto &queries = dev->queries.at(heap.handle);
			for (uint32_t i = 0; i < count; ++i)
				std::memcpy(dst.bytes.data() + offset + i * stride, &queries[first + i].value, sizeof(uint64_t));
		}, { dest.handle }, "resolve timestamp queries");
	}

	inline void CommandList::copy_texture_region(resource src, uint32_t, const subresource_box *, resource dst, uint32_t, const subresource_box *, filter_mode)
	{
		Device::Res &s = _dev.res[src.handle], &d = _dev.res[dst.handle];
		if (!s.alive || !d.alive) { _dev.log.error("copy with a destroyed resource"); return; }
		if (s.state != resource_usage::copy_source) _dev.log.error("copy source not in the copy source state");
		if (d.state != resource_usage::copy_dest) _dev.log.error("copy destination not in the copy destination state");
		if (s.desc.texture.width != d.desc.texture.width || s.desc.texture.height != d.desc.texture.height) _dev.log.error("copy between textures of different sizes");
		if (format_to_typeless(s.desc.texture.format) != format_to_typeless(d.desc.texture.format)) _dev.log.error("copy between incompatible formats");
		if (d.desc.heap == memory_heap::readback)
		{
			Device *dev = &_dev;
			const uint64_t h = dst.handle;
			_dev.record([dev, h]() { std::memcpy(dev->res[h].bytes.data(), dev->fake_counts, sizeof(dev->fake_counts)); }, { src.handle, dst.handle }, "readback copy");
		}
		else
			_dev.record(nullptr, { src.handle, dst.handle }, "copy");
	}

	inline void CommandList::clear_unordered_access_view_float(resource_view uav, const float[4], uint32_t, const rect *)
	{
		Device::Res *r = _dev.resource_of(uav.handle);
		if (r == nullptr || !r->alive) { _dev.log.error("clear of a missing view"); return; }
		if (r->state != resource_usage::unordered_access) _dev.log.error("clear of " + (r->name.empty() ? std::string("a texture") : r->name) + " outside the unordered access state");
		if (_dev.api_kind == Api::d3d12) { _dev.allocate_transient(false, 1); transient_this_frame += 1; }   // d3d12: one transient descriptor
		_dev.record(nullptr, { uav.handle, _dev.get_resource_from_view(uav).handle }, "clear");
	}

	inline void CommandList::clear_unordered_access_view_uint(resource_view uav, const uint32_t values[4], uint32_t count, const rect *rects)
	{
		const float f[4] = { static_cast<float>(values[0]), static_cast<float>(values[1]), static_cast<float>(values[2]), static_cast<float>(values[3]) };
		clear_unordered_access_view_float(uav, f, count, rects);
	}

	inline void CommandList::copy_texture_to_buffer(resource src, uint32_t, const subresource_box *, resource dst, uint64_t offset, uint32_t, uint32_t)
	{
		if (_dev.api_kind == Api::d3d11) { _dev.log.error("Direct3D 11: copy_texture_to_buffer (ReShade does not implement it there)"); return; }
		Device::Res &s = _dev.res[src.handle], &d = _dev.res[dst.handle];
		if (!s.alive || !d.alive) { _dev.log.error("copy with a destroyed resource"); return; }
		if (s.state != resource_usage::copy_source) _dev.log.error("copy source not in the copy source state");
		if (d.state != resource_usage::copy_dest) _dev.log.error("copy destination not in the copy destination state");
		if (_dev.api_kind == Api::d3d12 && (offset % 512) != 0) _dev.log.error("Direct3D 12: texture to buffer copy at an offset not 512-byte aligned");
		const uint64_t bytes = static_cast<uint64_t>(s.desc.texture.width) * s.desc.texture.height * 4;
		if (offset + bytes > d.bytes.size()) { _dev.log.error("texture to buffer copy past the end of the buffer"); return; }
		Device *dev = &_dev;
		const uint64_t h = dst.handle;
		_dev.record([dev, h, offset]() { std::memcpy(dev->res[h].bytes.data() + offset, dev->fake_counts, sizeof(dev->fake_counts)); }, { src.handle, dst.handle }, "readback copy");
	}

	inline void CommandList::generate_mipmaps(resource_view srv)
	{
		Device::Res *r = _dev.resource_of(srv.handle);
		if (r == nullptr || !r->alive) { _dev.log.error("generate_mipmaps of a missing view"); return; }
		if (r->state != resource_usage::shader_resource) _dev.log.error("generate_mipmaps outside the shader resource state");
		if ((r->desc.flags & resource_flags::generate_mipmaps) == 0) _dev.log.error("generate_mipmaps on a texture created without the flag");
		if (_dev.api_kind == Api::d3d12)
		{
			// d3d12: its own root signature and transient descriptors; every binding the add-on made is gone
			const uint32_t n = static_cast<uint32_t>(r->desc.texture.levels) * 2;
			_dev.allocate_transient(false, n); transient_this_frame += n;
			_root_sig = {}; _root.clear(); _pipeline = {};
		}
		else if (_dev.api_kind == Api::vulkan)
		{
			_push.clear(); _pipeline = {};
		}
		_dev.record(nullptr, { srv.handle }, "mips");
	}

	inline void CommandList::update_buffer_region(const void *data, resource dest, uint64_t offset, uint64_t size)
	{
		if (_dev.api_kind == Api::d3d12)
		{
			// d3d12_impl_command_list.cpp: a no-op (assert); the immediate list sends it to the device, which creates an upload buffer,
			// flushes the list and waits for the GPU: a full stall in the middle of the effects, every call.
			_dev.log.error("Direct3D 12: update_buffer_region in a command list (ReShade stalls the GPU for it, or ignores it)");
			return;
		}
		Device::Res &r = _dev.res[dest.handle];
		if (!r.alive) { _dev.log.error("update of a destroyed buffer"); return; }
		if (r.state != resource_usage::copy_dest) _dev.log.error("update_buffer_region outside the copy destination state");
		if (offset + size > r.bytes.size()) { _dev.log.error("update_buffer_region past the end"); return; }
		std::memcpy(r.bytes.data() + offset, data, static_cast<size_t>(size));
	}

	inline void CommandList::overlay_draw(resource_view font)
	{
		// ReShade's overlay pushes its font texture every frame; on Direct3D 12 it lands in the transient ring.
		if (_dev.api_kind != Api::d3d12)
			return;
		const uint32_t slot = _dev.allocate_transient(false, 1);
		transient_this_frame += 1;
		Descriptor d; d.type = descriptor_type::shader_resource_view; d.handle = font.handle; d.valid = true;
		_dev.view_heap[slot] = d;
		Device *dev = &_dev;
		_dev.record([dev, slot, d]() {
			if (!(dev->view_heap[slot] == d))
				dev->log.error("GPU, ReShade overlay: its font texture descriptor was overwritten before the overlay was drawn (garbled or red text)");
		}, { font.handle }, "overlay");
		_root_sig = {}; _root.clear();
	}

	inline void CommandList::effect_reads(const std::vector<resource_view> &v, const char *what)
	{
		std::set<uint64_t> used;
		for (resource_view x : v)
		{
			Device::Res *r = _dev.resource_of(x.handle);
			if (r == nullptr || !r->alive) { _dev.log.error(std::string(what) + ": the effect reads a missing texture"); continue; }
			if (_dev.api_kind != Api::d3d11 && r->state != resource_usage::shader_resource) _dev.log.error(std::string(what) + ": the effect reads " + (r->name.empty() ? "a texture" : r->name) + " outside the shader resource state");
			used.insert(x.handle);
		}
		_dev.record(nullptr, used, what);
	}

	// ---------------------------------------------------------------------------------------------------------------------------------
	class Runtime : public Stub_effect_runtime
	{
	public:
		struct Uniform { std::string name; format base; uint32_t rows, cols; float f[16] = {}; int32_t i[16] = {}; };
		struct Technique { std::string fx, name; bool enabled; };

		Runtime(Device &d, Queue &q) : dev(d), queue(q) {}
		Device &dev;
		Queue &queue;
		uint32_t width = 1280, height = 720;
		resource back_buffer = {};
		resource_view depth = {};
		int32_t framecount = 0;
		std::string preset;
		std::vector<Uniform> uniforms;
		std::vector<Technique> techniques;
		std::map<std::pair<std::string, std::string>, std::string> defines;
		std::map<std::string, resource_view> semantic;
		std::vector<std::string> reloads;

		device *get_device() override { return &dev; }
		command_queue *get_command_queue() override { return &queue; }
		void get_screenshot_width_and_height(uint32_t *w, uint32_t *h) const override { *w = width; *h = height; }
		resource get_back_buffer(uint32_t) override { return back_buffer; }
		uint32_t get_current_back_buffer_index() const override { return 0; }
		void get_current_preset_path(char *path, size_t *size) const override
		{
			if (path)
				std::memcpy(path, preset.c_str(), std::min(*size, preset.size() + 1));
			*size = preset.size() + 1;
		}

		effect_uniform_variable find_uniform_variable(const char *, const char *name) const override
		{
			if (std::strcmp(name, "framecount") == 0) return { 0xF00000 };
			for (size_t i = 0; i < uniforms.size(); ++i) if (uniforms[i].name == name) return { i + 1 };
			return {};
		}
		void get_uniform_variable_type(effect_uniform_variable v, format *base, uint32_t *rows, uint32_t *cols, uint32_t *array_length) const override
		{
			const Uniform &u = uniforms.at(v.handle - 1);
			if (base) *base = u.base;
			if (rows) *rows = u.rows;
			if (cols) *cols = u.cols;
			if (array_length) *array_length = 0;
		}
		void get_uniform_value_bool(effect_uniform_variable v, bool *values, size_t count, size_t) const override { for (size_t k = 0; k < count; ++k) values[k] = uniforms.at(v.handle - 1).i[k] != 0; }
		void get_uniform_value_float(effect_uniform_variable v, float *values, size_t count, size_t) const override { for (size_t k = 0; k < count; ++k) values[k] = uniforms.at(v.handle - 1).f[k]; }
		void get_uniform_value_int(effect_uniform_variable v, int32_t *values, size_t count, size_t) const override
		{
			if (v.handle == 0xF00000) { values[0] = framecount; return; }
			for (size_t k = 0; k < count; ++k) values[k] = uniforms.at(v.handle - 1).i[k];
		}
		void get_uniform_value_uint(effect_uniform_variable v, uint32_t *values, size_t count, size_t) const override { for (size_t k = 0; k < count; ++k) values[k] = static_cast<uint32_t>(uniforms.at(v.handle - 1).i[k]); }

		effect_texture_variable find_texture_variable(const char *, const char *name) const override { return { std::strcmp(name, "DepthBufferTex") == 0 ? 1u : 0u }; }
		void get_texture_binding(effect_texture_variable, resource_view *srv, resource_view *srv_srgb) const override { if (srv) *srv = depth; if (srv_srgb) *srv_srgb = depth; }
		void update_texture_bindings(const char *sem, resource_view srv, resource_view) override { semantic[sem] = srv; }

		void enumerate_techniques(const char *, void (*cb)(effect_runtime *, effect_technique, void *), void *user) override
		{
			for (size_t i = 0; i < techniques.size(); ++i) cb(this, { i + 1 }, user);
		}
		effect_technique find_technique(const char *fx, const char *name) override
		{
			for (size_t i = 0; i < techniques.size(); ++i) if (techniques[i].fx == fx && techniques[i].name == name) return { i + 1 };
			return {};
		}
		bool get_technique_state(effect_technique t) const override { return t.handle && techniques.at(t.handle - 1).enabled; }

		// ReShade 6.x scopes (runtime_api.cpp): an effect name with a '.' is the effect's own scope only, "PRESET" and "GLOBAL" one scope
		// each. Definitions live in 'defines' under that key ({ "PRESET", name }, { "GLOBAL", name }, { "X.fx", name }).
		// old_reshade_scopes: an older ReShade that knows no "PRESET" / "GLOBAL" scope (the add-on then cannot see them).
		bool old_reshade_scopes = false;
		// The effect's source: technique annotations def_<NAME> report the value ReShade compiled the effect with (every scope, the
		// effect's first, then the preset's, the global ones, and last the effect's own #define default), as ReShade's preprocessor does.
		std::string fx_source;
		std::string compiled_value(const std::string &fx, const std::string &name) const
		{
			for (const std::string &scope : { fx, std::string("PRESET"), std::string("GLOBAL") })
				if (const auto it = defines.find({ scope, name }); it != defines.end() && !it->second.empty())
					return it->second;
			const size_t at = fx_source.find("#define " + name + " ");
			if (at == std::string::npos)
				return {};
			size_t b = at + 8 + name.size();
			while (b < fx_source.size() && fx_source[b] == ' ') ++b;
			size_t e = b;
			while (e < fx_source.size() && fx_source[e] != ' ' && fx_source[e] != '\n' && fx_source[e] != '\r') ++e;
			return fx_source.substr(b, e - b);
		}
		bool get_annotation_float_from_technique(effect_technique t, const char *name, float *values, size_t count, size_t) const override
		{
			for (size_t k = 0; k < count; ++k) values[k] = 0.0f;
			if (!t.handle || std::strncmp(name, "def_", 4) != 0)
				return false;
			const size_t at = fx_source.find("    " + std::string(name) + " ");    // an annotation line: '    def_NAME   = NAME;'
			const size_t eq = at == std::string::npos ? at : fx_source.find_first_not_of(' ', at + 4 + std::strlen(name));
			if (eq == std::string::npos || fx_source[eq] != '=')
				return false;
			const std::string v = compiled_value(techniques.at(t.handle - 1).fx, name + 4);
			if (v.empty())
				return false;
			values[0] = static_cast<float>(std::atof(v.c_str()));
			return true;
		}

		bool get_preprocessor_definition_for_effect(const char *fx, const char *name, char *value, size_t *size) const override
		{
			if (old_reshade_scopes && fx && (std::strcmp(fx, "PRESET") == 0 || std::strcmp(fx, "GLOBAL") == 0))
				return false;
			const auto it = defines.find({ fx ? fx : "", name });
			if (it == defines.end() || it->second.empty()) return false;
			std::strncpy(value, it->second.c_str(), *size);
			value[*size - 1] = 0;
			*size = it->second.size() + 1;
			return true;
		}
		void set_preprocessor_definition_for_effect(const char *fx, const char *name, const char *value) override { defines[{ fx ? fx : "", name }] = value; }
		void reload_effect_next_frame(const char *fx) override { reloads.push_back(fx); }
	};
}
