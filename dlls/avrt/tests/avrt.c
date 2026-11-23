/*
 * Tests for the multimedia class scheduler client (avrt)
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

#include <windows.h>
#include <avrt.h>

#include "wine/test.h"

static void test_thread_characteristics(void)
{
    DWORD index = 0;
    HANDLE task;
    BOOL ret;
    int prio;

    ret = SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_ABOVE_NORMAL);
    ok(ret, "SetThreadPriority failed, error %lu.\n", GetLastError());

    task = AvSetMmThreadCharacteristicsW(L"Pro Audio", &index);
    ok(task != NULL, "AvSetMmThreadCharacteristicsW failed, error %lu.\n", GetLastError());

    /* MMCSS raises the thread above the normal band. */
    prio = GetThreadPriority(GetCurrentThread());
    ok(prio == THREAD_PRIORITY_TIME_CRITICAL || broken(prio == THREAD_PRIORITY_ABOVE_NORMAL),
            "Unexpected priority %d.\n", prio);

    ret = AvSetMmThreadPriority(task, AVRT_PRIORITY_HIGH);
    ok(ret, "AvSetMmThreadPriority failed, error %lu.\n", GetLastError());

    ret = AvRevertMmThreadCharacteristics(task);
    ok(ret, "AvRevertMmThreadCharacteristics failed, error %lu.\n", GetLastError());

    prio = GetThreadPriority(GetCurrentThread());
    ok(prio == THREAD_PRIORITY_ABOVE_NORMAL, "Unexpected priority %d.\n", prio);

    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_NORMAL);
}

START_TEST(avrt)
{
    test_thread_characteristics();
}
