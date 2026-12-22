# Third-party notices

charttable is a clean-room implementation of the published MapLibre Style
Specification (https://maplibre.org/maplibre-style-spec/). Its code derives
from two sources owned by this project's author: the lookout-core rendering
engine and the tile57 chart engine. No MapLibre source code is used in, or
was consulted for, the implementation, with the single disclosed exception
below.

The repository and its builds also have these parts, each under its own
license.

| Part | Where | License |
|---|---|---|
| earcut, a port | `src/layout/earcut.zig` | ISC |
| libwebp 1.4.0, libpng 1.6.44, zlib 1.3.1 | compiled into a default build | BSD-3-Clause, libpng-2.0, zlib |
| Vulkan headers | `vendor/vulkan/` | Apache-2.0 |
| fixtures of the MapLibre style spec | `test/spec/` | BSD-3-Clause and its notices |
| Inter and IBM Plex Mono | `docs/fm/style/kit/fonts/`, the docs site only | OFL-1.1 |

## mapbox/earcut: polygon triangulation (ISC)

`src/layout/earcut.zig` is a port of earcut.js from
https://github.com/mapbox/earcut. It
follows that library's structure and algorithms function for function:
linked-list rings, David Eberly's hole-bridge search, the z-order hash that
bounds the ear test, and the three-stage recovery when ear slicing stalls
(filter collinear points, cure local self-intersections, split on a
diagonal). The source was read on 2026-08-12 and ported deliberately.

There are two departures. The hole-bridge search scans the ring and has no
index of block bounding boxes. The z-order index sorts an array, and earcut
sorts the linked list in place with a merge sort.

earcut is ISC licensed. Its license, in full:

```
ISC License

Copyright (c) 2026, Mapbox

Permission to use, copy, modify, and/or distribute this software for any purpose
with or without fee is hereby granted, provided that the above copyright notice
and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH
REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND
FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT,
INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS
OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER
TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF
THIS SOFTWARE.
```

## Disclosure: maplibre-native-ffi (read during pre-design reconnaissance)

On 2026-08-12, before the clean-room policy for this project was set, an
automated survey of related local checkouts read the following from a
checkout of https://github.com/maplibre/maplibre-native-ffi (commit 6e72fca)
while orienting on a prior integration experiment:

- `README.md` (in full)
- `examples/zig-readback/main.zig` (first 30 lines, plus grep-matched lines)
- `build.zig` (10 grep-matched lines)
- `include/maplibre_native_c/runtime.h` (~18 grep-matched lines around the
  resource-provider declarations)
- `include/maplibre_native_c/surface.h`, `render_target.h`,
  `render_session.h`, `texture.h` (extracted symbol names only)
- `CMakePresets.json` (preset name strings only)

No C++ implementation sources (`src/`, `third_party/`, `cmake/`) were read.
None of the material above is incorporated in charttable, and the survey
findings derived from it were excluded from charttable's design inputs. It is
acknowledged here, with the project's license reproduced below, because it
was read at all.

### maplibre-native-ffi license

```
BSD 2-Clause License

Copyright (c) 2026, MapLibre contributors

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Vendored: MapLibre style-spec conformance test fixtures

`test/spec/expression/` contains the expression integration-test fixtures
(JSON test data) from https://github.com/maplibre/maplibre-style-spec at
commit `d881eef3be6a3602ff3434e1d9a20067b3fe1a31`, vendored 2026-08-12 as
charttable's conformance oracle. These are test *data*, run against
charttable's independent implementation; no implementation code from that
repository is used. The repository's license (BSD-3-Clause, plus the
additional notices it bundles) is reproduced in full at
`test/spec/LICENSE.txt` and applies to the vendored fixtures.

## Built from source: libwebp, libpng, and zlib

A default build downloads the published sources of these libraries through
the Zig package manager, at the versions and hashes of `build.zig.zon`, and
`build/codecs.zig` compiles them into charttable. The sources are not
modified. Each library of a release therefore contains this code on each
target, and so does a program that links it. Keep these notices with each
copy that you give to others.

A build with `-Dcodec-source=false` links the libraries of the platform, and
`-Dcodec-dir` links archives of your own. `-Dwebp=false` and `-Dlibpng=false`
leave the libraries out.

### libwebp 1.4.0 (`COPYING`)

```
Copyright (c) 2010, Google Inc. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

  * Redistributions of source code must retain the above copyright
    notice, this list of conditions and the following disclaimer.

  * Redistributions in binary form must reproduce the above copyright
    notice, this list of conditions and the following disclaimer in
    the documentation and/or other materials provided with the
    distribution.

  * Neither the name of Google nor the names of its contributors may
    be used to endorse or promote products derived from this software
    without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### libwebp 1.4.0 (`PATENTS`)

```
Additional IP Rights Grant (Patents)
------------------------------------

"These implementations" means the copyrightable works that implement the WebM
codecs distributed by Google as part of the WebM Project.

Google hereby grants to you a perpetual, worldwide, non-exclusive, no-charge,
royalty-free, irrevocable (except as stated in this section) patent license to
make, have made, use, offer to sell, sell, import, transfer, and otherwise
run, modify and propagate the contents of these implementations of WebM, where
such license applies only to those patent claims, both currently owned by
Google and acquired in the future, licensable by Google that are necessarily
infringed by these implementations of WebM. This grant does not include claims
that would be infringed only as a consequence of further modification of these
implementations. If you or your agent or exclusive licensee institute or order
or agree to the institution of patent litigation or any other patent
enforcement activity against any entity (including a cross-claim or
counterclaim in a lawsuit) alleging that any of these implementations of WebM
or any code incorporated within any of these implementations of WebM
constitute direct or contributory patent infringement, or inducement of
patent infringement, then any patent rights granted to you under this License
for these implementations of WebM shall terminate as of the date such
litigation is filed.
```

### libpng 1.6.44 (`LICENSE`)

```
COPYRIGHT NOTICE, DISCLAIMER, and LICENSE
=========================================

PNG Reference Library License version 2
---------------------------------------

 * Copyright (c) 1995-2024 The PNG Reference Library Authors.
 * Copyright (c) 2018-2024 Cosmin Truta.
 * Copyright (c) 2000-2002, 2004, 2006-2018 Glenn Randers-Pehrson.
 * Copyright (c) 1996-1997 Andreas Dilger.
 * Copyright (c) 1995-1996 Guy Eric Schalnat, Group 42, Inc.

The software is supplied "as is", without warranty of any kind,
express or implied, including, without limitation, the warranties
of merchantability, fitness for a particular purpose, title, and
non-infringement.  In no event shall the Copyright owners, or
anyone distributing the software, be liable for any damages or
other liability, whether in contract, tort or otherwise, arising
from, out of, or in connection with the software, or the use or
other dealings in the software, even if advised of the possibility
of such damage.

Permission is hereby granted to use, copy, modify, and distribute
this software, or portions hereof, for any purpose, without fee,
subject to the following restrictions:

 1. The origin of this software must not be misrepresented; you
    must not claim that you wrote the original software.  If you
    use this software in a product, an acknowledgment in the product
    documentation would be appreciated, but is not required.

 2. Altered source versions must be plainly marked as such, and must
    not be misrepresented as being the original software.

 3. This Copyright notice may not be removed or altered from any
    source or altered source distribution.


PNG Reference Library License version 1 (for libpng 0.5 through 1.6.35)
-----------------------------------------------------------------------

libpng versions 1.0.7, July 1, 2000, through 1.6.35, July 15, 2018 are
Copyright (c) 2000-2002, 2004, 2006-2018 Glenn Randers-Pehrson, are
derived from libpng-1.0.6, and are distributed according to the same
disclaimer and license as libpng-1.0.6 with the following individuals
added to the list of Contributing Authors:

    Simon-Pierre Cadieux
    Eric S. Raymond
    Mans Rullgard
    Cosmin Truta
    Gilles Vollant
    James Yu
    Mandar Sahastrabuddhe
    Google Inc.
    Vadim Barkov

and with the following additions to the disclaimer:

    There is no warranty against interference with your enjoyment of
    the library or against infringement.  There is no warranty that our
    efforts or the library will fulfill any of your particular purposes
    or needs.  This library is provided with all faults, and the entire
    risk of satisfactory quality, performance, accuracy, and effort is
    with the user.

Some files in the "contrib" directory and some configure-generated
files that are distributed with libpng have other copyright owners, and
are released under other open source licenses.

libpng versions 0.97, January 1998, through 1.0.6, March 20, 2000, are
Copyright (c) 1998-2000 Glenn Randers-Pehrson, are derived from
libpng-0.96, and are distributed according to the same disclaimer and
license as libpng-0.96, with the following individuals added to the
list of Contributing Authors:

    Tom Lane
    Glenn Randers-Pehrson
    Willem van Schaik

libpng versions 0.89, June 1996, through 0.96, May 1997, are
Copyright (c) 1996-1997 Andreas Dilger, are derived from libpng-0.88,
and are distributed according to the same disclaimer and license as
libpng-0.88, with the following individuals added to the list of
Contributing Authors:

    John Bowler
    Kevin Bracey
    Sam Bushell
    Magnus Holmgren
    Greg Roelofs
    Tom Tanner

Some files in the "scripts" directory have other copyright owners,
but are released under this license.

libpng versions 0.5, May 1995, through 0.88, January 1996, are
Copyright (c) 1995-1996 Guy Eric Schalnat, Group 42, Inc.

For the purposes of this copyright and license, "Contributing Authors"
is defined as the following set of individuals:

    Andreas Dilger
    Dave Martindale
    Guy Eric Schalnat
    Paul Schmidt
    Tim Wegner

The PNG Reference Library is supplied "AS IS".  The Contributing
Authors and Group 42, Inc. disclaim all warranties, expressed or
implied, including, without limitation, the warranties of
merchantability and of fitness for any purpose.  The Contributing
Authors and Group 42, Inc. assume no liability for direct, indirect,
incidental, special, exemplary, or consequential damages, which may
result from the use of the PNG Reference Library, even if advised of
the possibility of such damage.

Permission is hereby granted to use, copy, modify, and distribute this
source code, or portions hereof, for any purpose, without fee, subject
to the following restrictions:

 1. The origin of this source code must not be misrepresented.

 2. Altered versions must be plainly marked as such and must not
    be misrepresented as being the original source.

 3. This Copyright notice may not be removed or altered from any
    source or altered source distribution.

The Contributing Authors and Group 42, Inc. specifically permit,
without fee, and encourage the use of this source code as a component
to supporting the PNG file format in commercial products.  If you use
this source code in a product, acknowledgment is not required but would
be appreciated.
```

### zlib 1.3.1 (`LICENSE`)

```
Copyright notice:

 (C) 1995-2022 Jean-loup Gailly and Mark Adler

  This software is provided 'as-is', without any express or implied
  warranty.  In no event will the authors be held liable for any damages
  arising from the use of this software.

  Permission is granted to anyone to use this software for any purpose,
  including commercial applications, and to alter it and redistribute it
  freely, subject to the following restrictions:

  1. The origin of this software must not be misrepresented; you must not
     claim that you wrote the original software. If you use this software
     in a product, an acknowledgment in the product documentation would be
     appreciated but is not required.
  2. Altered source versions must be plainly marked as such, and must not be
     misrepresented as being the original software.
  3. This notice may not be removed or altered from any source distribution.

  Jean-loup Gailly        Mark Adler
  jloup@gzip.org          madler@alumni.caltech.edu
```

## Vendored: Vulkan headers

`vendor/vulkan/include/` has the Vulkan headers of the Khronos Group
(https://github.com/KhronosGroup/Vulkan-Headers), at header version 350.
Each file has its copyright line and `SPDX-License-Identifier: Apache-2.0`.
The license is at https://www.apache.org/licenses/LICENSE-2.0. The Vulkan
backend uses the headers at compile time only.

## Fonts of the docs site

`docs/fm/style/kit/fonts/` has the fonts Inter and IBM Plex Mono for the docs
site. Their licenses are in the same folder, in `LICENSE-Inter.txt` and
`LICENSE-IBM-Plex.txt`. No library of charttable contains them.

## Ongoing policy

Any future reading or use of MapLibre source code (maplibre-native,
maplibre-native-ffi, maplibre-gl-js, the maplibre-style-spec repository
including its reference JSON and test fixtures) must be recorded in this
file with the relevant license text. Implementing from the published
specification pages does not require a notice; vendoring or consulting
repository files does.
