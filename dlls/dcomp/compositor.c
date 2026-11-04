/*
 * DirectComposition window compositor
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with this library; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA
 */

/* There is no DWM to hand composition trees to, so a single thread per
 * process emulates it. Every pass it takes a snapshot of all composition
 * targets under the dcomp lock, then, without holding that lock, reads the
 * last presented frame of each content object back through D3D11 and draws
 * the result of each window's targets into that window with GDI.
 *
 * All targets of one window are drawn in one pass and in DirectComposition
 * order: non-topmost targets below topmost targets, each tree depth-first in
 * z-order, with visual offsets and rectangle clips applied. A window is only
 * redrawn when one of its layers presented a new frame, the tree changed, or
 * the window lost what was drawn into it. */

#include <stdarg.h>
#include <stdlib.h>

#define COBJMACROS
#include "windef.h"
#include "winbase.h"
#include "wingdi.h"
#include "winuser.h"
#include "dcomp_private.h"
#include "dxgi1_2.h"
#include "wine/debug.h"

WINE_DEFAULT_DEBUG_CHANNEL(dcomp);

/* All targets of the process, protected by the dcomp lock. */
static struct list compositor_targets = LIST_INIT(compositor_targets);
static BOOL compositor_running;
static LONG compositor_generation;

/* Content read back from a swapchain or a composition surface. Only the
 * compositor thread uses these. They hold no references: an entry is dropped
 * as soon as its content is no longer part of any composition tree, so that
 * the compositor never keeps an application's devices alive. */
struct layer_frame
{
    struct list entry;
    const IUnknown *content;
    UINT64 serial;
    /* Swapchain description, refreshed when the buffers are resized. GetDesc1()
     * is not called every pass because it prints a FIXME each time. */
    BOOL have_desc;
    DXGI_SWAP_CHAIN_DESC1 desc;
    UINT width, height;
    DWORD *bits;
    BOOL used;
};

/* One layer of a window, as found in the snapshot. */
struct layer
{
    HWND hwnd;
    BOOL topmost;
    IUnknown *content;
    GUID content_iid;
    int x, y;
    RECT clip;
};

struct layer_key
{
    IUnknown *content;
    UINT64 serial;
    UINT width, height;
    int x, y;
    RECT clip;
};

struct window_cache
{
    struct list entry;
    HWND hwnd;
    HDC dc;
    HBITMAP bitmap, old_bitmap;
    DWORD *bits;    /* what was last drawn into the window */
    DWORD *compose; /* the frame being composed */
    UINT width, height;
    struct layer_key *keys;
    unsigned int key_count;
    LONG generation;
    DWORD last_blit;
    BOOL valid, needs_blit, used;
};

/* State owned by one compositor thread. */
struct compositor
{
    struct list layer_frames;
    struct list window_caches;
};

void compositor_add_target(struct composition_target *target)
{
    dcomp_lock();
    list_add_tail(&compositor_targets, &target->compositor_entry);
    InterlockedIncrement(&compositor_generation);
    dcomp_unlock();
}

/* Called with the dcomp lock held. */
void compositor_remove_target(struct composition_target *target)
{
    list_remove(&target->compositor_entry);
    InterlockedIncrement(&compositor_generation);
}

static void snapshot_visual(struct layer **layers, unsigned int *count, unsigned int *capacity,
        const struct composition_target *target, const struct composition_visual *visual,
        int x, int y, RECT clip)
{
    const struct composition_visual *child;
    struct layer *layer;
    RECT visual_clip;

    x += (int)visual->offset_x;
    y += (int)visual->offset_y;

    if (visual->has_clip)
    {
        visual_clip.left = x + (int)visual->clip.left;
        visual_clip.top = y + (int)visual->clip.top;
        visual_clip.right = x + (int)visual->clip.right;
        visual_clip.bottom = y + (int)visual->clip.bottom;
        if (!IntersectRect(&clip, &clip, &visual_clip))
            return;
    }

    if (visual->content)
    {
        if (*count == *capacity)
        {
            unsigned int new_capacity = max(16, *capacity * 2);
            struct layer *new_layers;

            if (!(new_layers = realloc(*layers, new_capacity * sizeof(**layers))))
                return;
            *layers = new_layers;
            *capacity = new_capacity;
        }
        layer = &(*layers)[(*count)++];
        layer->hwnd = target->hwnd;
        layer->topmost = !!target->topmost;
        layer->content = visual->content;
        IUnknown_AddRef(layer->content);
        layer->content_iid = visual->content_iid;
        layer->x = x;
        layer->y = y;
        layer->clip = clip;
    }

    LIST_FOR_EACH_ENTRY(child, &visual->child_visuals, struct composition_visual, entry)
        snapshot_visual(layers, count, capacity, target, child, x, y, clip);
}

/* Takes the snapshot. Returns FALSE when there are no targets left. */
static BOOL take_snapshot(struct layer **layers, unsigned int *count, LONG *generation)
{
    unsigned int capacity = 0, pass;
    struct composition_target *target;
    static const RECT unlimited = {INT_MIN / 2, INT_MIN / 2, INT_MAX / 2, INT_MAX / 2};
    BOOL any;

    *layers = NULL;
    *count = 0;

    dcomp_lock();
    any = !list_empty(&compositor_targets);
    *generation = compositor_generation;
    /* Non-topmost targets are composed below topmost targets. */
    for (pass = 0; pass < 2; ++pass)
    {
        LIST_FOR_EACH_ENTRY(target, &compositor_targets, struct composition_target, compositor_entry)
        {
            if (!target->root || target->shared_visual_handle || !!target->topmost != (pass == 1))
                continue;
            snapshot_visual(layers, count, &capacity, target,
                    impl_from_IDCompositionVisual(target->root), 0, 0, unlimited);
        }
    }
    if (!any)
        compositor_running = FALSE;
    dcomp_unlock();

    return any;
}

static struct layer_frame *get_layer_frame(struct compositor *compositor, IUnknown *content)
{
    struct layer_frame *frame;

    LIST_FOR_EACH_ENTRY(frame, &compositor->layer_frames, struct layer_frame, entry)
    {
        if (frame->content == content)
            return frame;
    }

    if (!(frame = calloc(1, sizeof(*frame))))
        return NULL;
    frame->content = content;
    list_add_tail(&compositor->layer_frames, &frame->entry);
    return frame;
}

static void free_layer_frame(struct layer_frame *frame)
{
    list_remove(&frame->entry);
    free(frame->bits);
    free(frame);
}

static HRESULT get_swapchain_texture(IDXGISwapChain1 *swapchain, struct layer_frame *frame,
        ID3D11Texture2D **texture)
{
    D3D11_TEXTURE2D_DESC texture_desc;
    unsigned int attempt;
    HRESULT hr = E_FAIL;

    for (attempt = 0; attempt < 2; ++attempt)
    {
        if (!frame->have_desc)
        {
            if (FAILED(hr = IDXGISwapChain1_GetDesc1(swapchain, &frame->desc)))
                return hr;
            frame->have_desc = TRUE;
        }

        /* Wine's swapchains rotate their buffers on present: the most recently
         * presented frame is in the last buffer, and buffer 0 is the one the
         * application draws the next frame into. */
        hr = IDXGISwapChain1_GetBuffer(swapchain, frame->desc.BufferCount ? frame->desc.BufferCount - 1 : 0,
                &IID_ID3D11Texture2D, (void **)texture);
        if (SUCCEEDED(hr))
        {
            ID3D11Texture2D_GetDesc(*texture, &texture_desc);
            if (texture_desc.Width == frame->desc.Width && texture_desc.Height == frame->desc.Height)
                return hr;
            ID3D11Texture2D_Release(*texture);
            *texture = NULL;
        }
        frame->have_desc = FALSE;
    }
    return FAILED(hr) ? hr : E_FAIL;
}

/* Finds the texture holding the last completed frame of a layer. Returns
 * S_FALSE if there is no frame newer than the one in "frame". */
static HRESULT get_layer_texture(const struct layer *layer, struct layer_frame *frame,
        ID3D11Texture2D **texture, UINT64 *serial, BOOL *opaque)
{
    struct composition_surface *surface_impl;
    IDCompositionSurface *surface;
    IDXGISwapChain1 *swapchain;
    UINT present_count;
    HRESULT hr;

    *texture = NULL;
    *opaque = FALSE;

    if (IsEqualGUID(&layer->content_iid, &IID_IDXGISwapChain1))
    {
        if (FAILED(hr = IUnknown_QueryInterface(layer->content, &IID_IDXGISwapChain1, (void **)&swapchain)))
            return hr;

        if (FAILED(hr = IDXGISwapChain1_GetLastPresentCount(swapchain, &present_count))
                || !present_count || (frame->bits && frame->serial == present_count))
        {
            IDXGISwapChain1_Release(swapchain);
            return FAILED(hr) ? hr : S_FALSE;
        }

        hr = get_swapchain_texture(swapchain, frame, texture);
        IDXGISwapChain1_Release(swapchain);
        *serial = present_count;
        *opaque = frame->desc.AlphaMode == DXGI_ALPHA_MODE_IGNORE;
        return hr;
    }

    if (IsEqualGUID(&layer->content_iid, &IID_IDCompositionSurface))
    {
        if (FAILED(hr = IUnknown_QueryInterface(layer->content, &IID_IDCompositionSurface, (void **)&surface)))
            return hr;

        surface_impl = unsafe_impl_from_IDCompositionSurface(surface);
        *serial = (ULONG)ReadNoFence(&surface_impl->serial);
        if (!IsEqualGUID(&surface_impl->physical_surface_iid, &IID_IDXGISurface))
            hr = E_NOTIMPL;
        else if (frame->bits && frame->serial == *serial)
            hr = S_FALSE;
        else
            hr = IUnknown_QueryInterface(surface_impl->physical_surface, &IID_ID3D11Texture2D, (void **)texture);
        *opaque = surface_impl->alpha_mode == DXGI_ALPHA_MODE_IGNORE;
        IDCompositionSurface_Release(surface);
        return hr;
    }

    return E_NOTIMPL;
}

static HRESULT read_layer_frame(struct layer_frame *frame, ID3D11Texture2D *texture, BOOL opaque)
{
    static unsigned int warned_format, warned_multisample;
    D3D11_TEXTURE2D_DESC desc, staging_desc;
    D3D11_MAPPED_SUBRESOURCE map;
    ID3D11DeviceContext *context;
    ID3D11Texture2D *staging;
    ID3D11Device *device;
    BOOL swizzle, force_alpha;
    const BYTE *src_row;
    unsigned int x, y;
    DWORD *dst, pixel;
    HRESULT hr;

    ID3D11Texture2D_GetDesc(texture, &desc);
    switch (desc.Format)
    {
        case DXGI_FORMAT_B8G8R8A8_UNORM:
        case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
            swizzle = FALSE;
            force_alpha = opaque;
            break;
        case DXGI_FORMAT_B8G8R8X8_UNORM:
        case DXGI_FORMAT_B8G8R8X8_UNORM_SRGB:
            swizzle = FALSE;
            force_alpha = TRUE;
            break;
        case DXGI_FORMAT_R8G8B8A8_UNORM:
        case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB:
            swizzle = TRUE;
            force_alpha = opaque;
            break;
        default:
            if (!warned_format++)
                FIXME("Unsupported content format %#x.\n", desc.Format);
            return E_NOTIMPL;
    }
    if (desc.SampleDesc.Count > 1)
    {
        if (!warned_multisample++)
            FIXME("Multisampled content is not supported.\n");
        return E_NOTIMPL;
    }

    ID3D11Texture2D_GetDevice(texture, &device);

    staging_desc = desc;
    staging_desc.MipLevels = 1;
    staging_desc.ArraySize = 1;
    staging_desc.Usage = D3D11_USAGE_STAGING;
    staging_desc.BindFlags = 0;
    staging_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    staging_desc.MiscFlags = 0;
    if (FAILED(hr = ID3D11Device_CreateTexture2D(device, &staging_desc, NULL, &staging)))
    {
        ERR("Failed to create a staging texture, hr %#lx.\n", hr);
        ID3D11Device_Release(device);
        return hr;
    }

    if (frame->width != desc.Width || frame->height != desc.Height || !frame->bits)
    {
        free(frame->bits);
        frame->width = frame->height = 0;
        if (!(frame->bits = malloc((size_t)desc.Width * desc.Height * sizeof(*frame->bits))))
        {
            ID3D11Texture2D_Release(staging);
            ID3D11Device_Release(device);
            return E_OUTOFMEMORY;
        }
        frame->width = desc.Width;
        frame->height = desc.Height;
    }

    /* Each call takes the wined3d lock by itself, and neither call depends on
     * or changes pipeline state the application may have bound. */
    ID3D11Device_GetImmediateContext(device, &context);
    ID3D11DeviceContext_CopySubresourceRegion(context, (ID3D11Resource *)staging, 0, 0, 0, 0,
            (ID3D11Resource *)texture, 0, NULL);
    hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &map);
    TRACE("Read back %ux%u, format %#x, hr %#lx.\n", desc.Width, desc.Height, desc.Format, hr);
    if (SUCCEEDED(hr))
    {
        for (y = 0; y < desc.Height; ++y)
        {
            src_row = (const BYTE *)map.pData + (size_t)y * map.RowPitch;
            dst = frame->bits + (size_t)y * desc.Width;
            if (!swizzle && !force_alpha)
            {
                memcpy(dst, src_row, desc.Width * sizeof(*dst));
                continue;
            }
            for (x = 0; x < desc.Width; ++x)
            {
                pixel = ((const DWORD *)src_row)[x];
                if (swizzle)
                    pixel = (pixel & 0xff00ff00) | ((pixel & 0xff) << 16) | ((pixel >> 16) & 0xff);
                if (force_alpha)
                    pixel |= 0xff000000;
                dst[x] = pixel;
            }
        }
        ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);
    }
    else
    {
        ERR("Failed to map the staging texture, hr %#lx.\n", hr);
    }
    ID3D11DeviceContext_Release(context);
    ID3D11Texture2D_Release(staging);
    ID3D11Device_Release(device);
    return hr;
}

static struct window_cache *get_window_cache(struct compositor *compositor, HWND hwnd)
{
    struct window_cache *cache;

    LIST_FOR_EACH_ENTRY(cache, &compositor->window_caches, struct window_cache, entry)
    {
        if (cache->hwnd == hwnd)
            return cache;
    }

    if (!(cache = calloc(1, sizeof(*cache))))
        return NULL;
    cache->hwnd = hwnd;
    list_add_tail(&compositor->window_caches, &cache->entry);
    return cache;
}

static void free_window_bitmap(struct window_cache *cache)
{
    if (cache->dc)
    {
        SelectObject(cache->dc, cache->old_bitmap);
        DeleteObject(cache->bitmap);
        DeleteDC(cache->dc);
    }
    free(cache->compose);
    cache->dc = NULL;
    cache->bitmap = cache->old_bitmap = NULL;
    cache->bits = cache->compose = NULL;
    cache->width = cache->height = 0;
    cache->valid = FALSE;
}

static void free_window_cache(struct window_cache *cache)
{
    list_remove(&cache->entry);
    free_window_bitmap(cache);
    free(cache->keys);
    free(cache);
}

static BOOL resize_window_bitmap(struct window_cache *cache, UINT width, UINT height)
{
    BITMAPINFO info = {{sizeof(info.bmiHeader)}};

    if (cache->dc && cache->width == width && cache->height == height)
        return TRUE;

    free_window_bitmap(cache);
    if (!width || !height)
        return FALSE;

    info.bmiHeader.biWidth = width;
    info.bmiHeader.biHeight = -(LONG)height;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    if (!(cache->compose = malloc((size_t)width * height * sizeof(*cache->compose))))
        return FALSE;
    if (!(cache->dc = CreateCompatibleDC(NULL)))
    {
        free(cache->compose);
        cache->compose = NULL;
        return FALSE;
    }
    if (!(cache->bitmap = CreateDIBSection(cache->dc, &info, DIB_RGB_COLORS, (void **)&cache->bits, NULL, 0)))
    {
        DeleteDC(cache->dc);
        cache->dc = NULL;
        free(cache->compose);
        cache->compose = NULL;
        return FALSE;
    }
    cache->old_bitmap = SelectObject(cache->dc, cache->bitmap);
    cache->width = width;
    cache->height = height;
    return TRUE;
}

/* Premultiplied "over": dst = src + dst * (1 - src_alpha). */
static void blend_layer(struct window_cache *cache, const struct layer_frame *frame, int x, int y, const RECT *clip)
{
    RECT dst_rect, frame_rect;
    unsigned int i, j, width;
    const DWORD *src;
    DWORD *dst, s, d, inv;

    SetRect(&frame_rect, x, y, x + frame->width, y + frame->height);
    SetRect(&dst_rect, 0, 0, cache->width, cache->height);
    if (!IntersectRect(&dst_rect, &dst_rect, &frame_rect) || !IntersectRect(&dst_rect, &dst_rect, clip))
        return;

    width = dst_rect.right - dst_rect.left;
    for (j = dst_rect.top; j < dst_rect.bottom; ++j)
    {
        src = frame->bits + (size_t)(j - y) * frame->width + (dst_rect.left - x);
        dst = cache->compose + (size_t)j * cache->width + dst_rect.left;
        for (i = 0; i < width; ++i)
        {
            s = src[i];
            if ((s >> 24) == 0xff || !dst[i])
            {
                dst[i] = s;
                continue;
            }
            if (!s)
                continue;
            d = dst[i];
            inv = 0xff - (s >> 24);
            dst[i] = s + ((((d & 0x00ff00ff) * inv + 0x00800080) >> 8) & 0x00ff00ff)
                    + ((((d >> 8) & 0x00ff00ff) * inv + 0x00800080) & 0xff00ff00);
        }
    }
}

/* Copies the composed frame into the window bitmap. Returns the bounding
 * rectangle of the pixels that changed, and whether all of them are opaque. */
static void update_window_bitmap(struct window_cache *cache, RECT *dirty, BOOL *opaque)
{
    unsigned int x, y, left, right;
    const DWORD *src;
    DWORD *dst;

    SetRectEmpty(dirty);
    *opaque = TRUE;
    for (y = 0; y < cache->height; ++y)
    {
        src = cache->compose + (size_t)y * cache->width;
        dst = cache->bits + (size_t)y * cache->width;
        if (!memcmp(src, dst, cache->width * sizeof(*dst)))
            continue;
        for (left = 0; src[left] == dst[left]; ++left);
        for (right = cache->width; src[right - 1] == dst[right - 1]; --right);
        for (x = left; x < right; ++x)
        {
            if ((src[x] >> 24) != 0xff)
                *opaque = FALSE;
        }
        memcpy(dst + left, src + left, (right - left) * sizeof(*dst));
        if (IsRectEmpty(dirty))
            SetRect(dirty, left, y, right, y + 1);
        else
        {
            dirty->left = min(dirty->left, (LONG)left);
            dirty->right = max(dirty->right, (LONG)right);
            dirty->bottom = y + 1;
        }
    }
}

static BOOL bitmap_is_opaque(const struct window_cache *cache, const RECT *rect)
{
    unsigned int x, y;
    const DWORD *row;

    for (y = rect->top; y < rect->bottom; ++y)
    {
        row = cache->bits + (size_t)y * cache->width;
        for (x = rect->left; x < rect->right; ++x)
        {
            if ((row[x] >> 24) != 0xff)
                return FALSE;
        }
    }
    return TRUE;
}

static BOOL window_has_pending_paint(HWND hwnd)
{
    RECT rect;

    return GetUpdateRect(hwnd, &rect, FALSE);
}

static void compose_window(struct compositor *compositor, struct window_cache *cache,
        const struct layer *layers, unsigned int count, LONG generation)
{
    static const BLENDFUNCTION blend = {AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
    struct layer_key *keys = NULL;
    DPI_AWARENESS_CONTEXT old_context;
    struct layer_frame *frame;
    ID3D11Texture2D *texture;
    unsigned int i, key_count = 0;
    BOOL topmost = FALSE, changed, pending, opaque = FALSE;
    DWORD now = GetTickCount();
    UINT64 serial = 0;
    RECT client, dirty;
    HRESULT hr;
    HDC dc;

    if (!IsWindow(cache->hwnd))
        return;

    old_context = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(cache->hwnd));
    GetClientRect(cache->hwnd, &client);

    if (!IsWindowVisible(cache->hwnd))
    {
        cache->needs_blit = TRUE;
        goto done;
    }

    if (!(keys = calloc(count ? count : 1, sizeof(*keys))))
        goto done;

    /* Bring the layer frames up to date. */
    for (i = 0; i < count; ++i)
    {
        if (layers[i].hwnd != cache->hwnd)
            continue;
        topmost |= layers[i].topmost;

        if (!(frame = get_layer_frame(compositor, layers[i].content)))
            continue;
        frame->used = TRUE;

        hr = get_layer_texture(&layers[i], frame, &texture, &serial, &opaque);
        if (hr == S_OK)
        {
            if (SUCCEEDED(read_layer_frame(frame, texture, opaque)))
                frame->serial = serial;
            ID3D11Texture2D_Release(texture);
        }
        if (!frame->bits || FAILED(hr))
            continue;

        keys[key_count].content = layers[i].content;
        keys[key_count].serial = frame->serial;
        keys[key_count].width = frame->width;
        keys[key_count].height = frame->height;
        keys[key_count].x = layers[i].x;
        keys[key_count].y = layers[i].y;
        keys[key_count].clip = layers[i].clip;
        ++key_count;
    }

    changed = !cache->valid || cache->generation != generation || cache->key_count != key_count
            || memcmp(cache->keys, keys, key_count * sizeof(*keys))
            || cache->width != client.right || cache->height != client.bottom;

    /* Whatever is drawn while a paint is pending may be erased by it, so draw
     * everything again once it has been handled. */
    if ((pending = window_has_pending_paint(cache->hwnd)))
        cache->needs_blit = TRUE;

    if (!changed && (pending || (!cache->needs_blit && now - cache->last_blit < 1000)))
        goto done;

    SetRectEmpty(&dirty);
    if (changed)
    {
        if (cache->width != client.right || cache->height != client.bottom)
        {
            if (!resize_window_bitmap(cache, client.right, client.bottom))
                goto done;
            cache->needs_blit = TRUE;
        }

        memset(cache->compose, 0, (size_t)cache->width * cache->height * sizeof(*cache->compose));
        for (i = 0; i < count; ++i)
        {
            if (layers[i].hwnd != cache->hwnd)
                continue;
            LIST_FOR_EACH_ENTRY(frame, &compositor->layer_frames, struct layer_frame, entry)
            {
                if (frame->content == layers[i].content && frame->bits)
                {
                    blend_layer(cache, frame, layers[i].x, layers[i].y, &layers[i].clip);
                    break;
                }
            }
        }
        update_window_bitmap(cache, &dirty, &opaque);

        free(cache->keys);
        cache->keys = keys;
        keys = NULL;
        cache->key_count = key_count;
        cache->generation = generation;
        cache->valid = TRUE;
    }

    if (!cache->dc)
        goto done;

    if (cache->needs_blit || now - cache->last_blit >= 1000)
    {
        SetRect(&dirty, 0, 0, cache->width, cache->height);
        opaque = bitmap_is_opaque(cache, &dirty);
    }
    if (IsRectEmpty(&dirty))
        goto done;

    TRACE("Drawing %s into window %p, %u layers, opaque %d.\n", wine_dbgstr_rect(&dirty), cache->hwnd,
            cache->key_count, opaque);

    /* Topmost content is drawn over child windows, the rest below them. */
    if ((dc = GetDCEx(cache->hwnd, 0, DCX_CACHE | (topmost ? 0 : DCX_CLIPCHILDREN))))
    {
        GdiFlush();
        if (opaque)
            BitBlt(dc, dirty.left, dirty.top, dirty.right - dirty.left, dirty.bottom - dirty.top,
                    cache->dc, dirty.left, dirty.top, SRCCOPY);
        else
            GdiAlphaBlend(dc, dirty.left, dirty.top, dirty.right - dirty.left, dirty.bottom - dirty.top,
                    cache->dc, dirty.left, dirty.top, dirty.right - dirty.left, dirty.bottom - dirty.top, blend);
        ReleaseDC(cache->hwnd, dc);
        cache->last_blit = now;
        cache->needs_blit = pending;
    }

done:
    free(keys);
    SetThreadDpiAwarenessContext(old_context);
}

/* Returns FALSE when there are no targets left. */
static BOOL composite(struct compositor *compositor)
{
    struct window_cache *cache, *next_cache;
    struct layer_frame *frame, *next_frame;
    struct layer *layers;
    unsigned int count, i;
    LONG generation;
    BOOL any;

    any = take_snapshot(&layers, &count, &generation);

    LIST_FOR_EACH_ENTRY(cache, &compositor->window_caches, struct window_cache, entry)
        cache->used = FALSE;
    LIST_FOR_EACH_ENTRY(frame, &compositor->layer_frames, struct layer_frame, entry)
        frame->used = FALSE;

    for (i = 0; i < count; ++i)
    {
        if (!(cache = get_window_cache(compositor, layers[i].hwnd)) || cache->used)
            continue;
        cache->used = TRUE;
        compose_window(compositor, cache, layers, count, generation);
    }

    LIST_FOR_EACH_ENTRY_SAFE(cache, next_cache, &compositor->window_caches, struct window_cache, entry)
    {
        if (!cache->used)
            free_window_cache(cache);
    }
    LIST_FOR_EACH_ENTRY_SAFE(frame, next_frame, &compositor->layer_frames, struct layer_frame, entry)
    {
        if (!frame->used)
            free_layer_frame(frame);
    }

    for (i = 0; i < count; ++i)
        IUnknown_Release(layers[i].content);
    free(layers);
    return any;
}

static DWORD WINAPI compositor_thread_proc(void *module)
{
    struct compositor compositor;
    unsigned int frequency;
    HDC hdc;

    SetThreadDescription(GetCurrentThread(), L"wine_dcomp_compositor");
    list_init(&compositor.layer_frames);
    list_init(&compositor.window_caches);

    /* TODO: Wait for vertical blanks instead. */
    hdc = GetDC(0);
    frequency = GetDeviceCaps(hdc, VREFRESH);
    ReleaseDC(0, hdc);
    if (frequency < 24 || frequency > 1000)
        frequency = 60;

    /* Checking for new frames is cheap; frames are only read back after a
     * present, and windows only redrawn when something changed. */
    while (composite(&compositor))
        Sleep(1000 / frequency);

    /* No targets were left, so composite() released every cache entry. */
    TRACE("Compositor thread exiting.\n");
    FreeLibraryAndExitThread(module, 0);
}

void compositor_commit(void)
{
    HMODULE module;
    HANDLE thread;

    InterlockedIncrement(&compositor_generation);

    dcomp_lock();
    if (!compositor_running && !list_empty(&compositor_targets))
    {
        /* Keep dcomp.dll loaded until the thread has exited. */
        if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, (const WCHAR *)compositor_commit, &module))
        {
            if ((thread = CreateThread(NULL, 0, compositor_thread_proc, module, 0, NULL)))
            {
                compositor_running = TRUE;
                CloseHandle(thread);
            }
            else
            {
                ERR("Failed to create the compositor thread, error %lu.\n", GetLastError());
                FreeLibrary(module);
            }
        }
    }
    dcomp_unlock();
}
