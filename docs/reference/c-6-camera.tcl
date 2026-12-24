# The C API: camera (include/charttable.h).

command charttable_set_view {
    group {c:Camera}
    synopsis {void charttable_set_view(charttable *, const charttable_view *);}
    summary {Moves the camera to a position, a zoom, and a bearing.}
    description {
        The move is immediate, and it stops an ease of the zoom and a fling. The zoom stays in the range of `charttable_set_zoom_range`. The latitude moves toward the equator when the view shows an area past the top or the bottom of the map.

        `bearing_deg` turns the map. It is in degrees, and 0 has north at the top. charttable has no pitch.

        > [!WARNING]
        > A positive `bearing_deg` turns the picture clockwise: with 90, north is at the right and west is at the top. The `bearing` of the style spec has the opposite sign: with 90, east is at the top. For a bearing of the style spec, or for a course at the top, call `charttable_set_view_up`.
    }
    argument view { summary {The new view: `lon` and `lat` in degrees, `zoom`, and `bearing_deg`. The call copies it. NULL has no effect.} }
    code c {
        charttable_view v = { .lon = -76.48, .lat = 38.98, .zoom = 12 };
        charttable_set_view(ct, &v);
    }
    see {charttable_set_view_up charttable_get_view charttable_set_zoom_range charttable_zoom_toward}
    zig {
        synopsis {pub fn setView(self: *Map, lon: f64, lat: f64, zoom: f64) void}
        description {`setView` is a method of `charttable.map_object.Map`. It does not set the bearing: the field `cam.rotation` of the map has the bearing in radians, with the sign of `bearing_deg`.}
    }
}

command charttable_get_view {
    group {c:Camera}
    synopsis {void charttable_get_view(charttable *, charttable_view *);}
    summary {Gives the position, the zoom, and the bearing of the camera.}
    description {
        During an ease of the zoom, the call gives the zoom of this moment, and not the target. A pan or a zoom puts the longitude into the range from -180 to 180. Before that, the call gives the longitude that the host set, also outside this range. When the handle is NULL, the call does not write the struct.
    }
    argument view { summary {Gets the view. NULL has no effect.} }
    code c {
        charttable_view v = { 0 };
        charttable_get_view(ct, &v);
        printf("%.5f %.5f z%.2f\n", v.lon, v.lat, v.zoom);
    }
    see {charttable_set_view charttable_get_view_up}
    zig {
        synopsis {pub fn camera(self: *Map) *cameras.Camera}
        description {Read the fields `center`, `zoom`, and `rotation` of the `Camera`. `charttable.camera.worldToLonLat` gives the longitude in `x` and the latitude in `y`.}
        code {
            const cam = map.camera();
            const at = charttable.camera.worldToLonLat(cam.center);
            std.debug.print("{d:.5} {d:.5} z{d:.2}\n", .{ at.x, at.y, cam.zoom });
        }
    }
}

command charttable_set_view_up {
    group {c:Camera}
    synopsis {int charttable_set_view_up(charttable *, double lon, double lat, double zoom,
                           double up_deg);}
    summary {Moves the camera, and puts a compass direction at the top.}
    description {
        The call does the same as `charttable_set_view`, with another way to say the turn. With `up_deg` 0, north is at the top. With 90, east is there. This is the `bearing` of the style spec, and the course of a boat for a map with the course at the top.

        The direction is from true north. A compass and many other instruments give a magnetic course, and the two can be 15 degrees or more apart. Add the variation of the place first.
    }
    argument lon { summary {The longitude in degrees.} }
    argument lat { summary {The latitude in degrees.} }
    argument zoom { summary {The zoom.} }
    argument up_deg { summary {The compass direction at the top, in degrees. Each finite value is good: -90 is the same as 270.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {A value is not a finite number. The camera does not move.}
    code c {
        /* The course of the boat is at the top. */
        charttable_set_view_up(ct, boat.lon, boat.lat, 14, boat.course_true_deg);
    }
    see {charttable_get_view_up charttable_set_view}
    zig {
        synopsis {pub fn setView(self: *Map, lon: f64, lat: f64, zoom: f64) void}
        description {In Zig, set `cam.rotation` of the map after `setView`: the direction in radians, with the opposite sign.}
    }
}

command charttable_get_view_up {
    group {c:Camera}
    synopsis {double charttable_get_view_up(charttable *);}
    summary {Gives the compass direction at the top of the picture.}
    description {
        The answer is in degrees, 0 or more and below 360. It is right after each call that turns the map, also after `charttable_set_view`.
    }
    returns {The direction, or 0 when the handle is NULL.}
    code c {
        draw_compass(charttable_get_view_up(ct));
    }
    see {charttable_set_view_up charttable_get_view}
}

command charttable_set_zoom_range {
    group {c:Camera}
    synopsis {void charttable_set_zoom_range(charttable *, double min_zoom, double max_zoom);}
    summary {Sets the lowest and the highest zoom of the camera.}
    description {
        The default is 0 to 24. Each function that changes the zoom stays in the range. When the zoom of this moment is outside the new range, the camera moves into it at once.

        The order of the two values does not matter: the smaller one is the lowest zoom.
    }
    argument min_zoom { summary {The lowest zoom.} }
    argument max_zoom { summary {The highest zoom.} }
    code c {
        charttable_set_zoom_range(ct, 4, 18);
    }
    see {charttable_set_view charttable_zoom_toward}
    zig {
        synopsis {pub fn setZoomRange(self: *Map, min_zoom: f64, max_zoom: f64) void}
    }
}

command charttable_pan {
    group {c:Camera}
    synopsis {void charttable_pan(charttable *, float dx_pt, float dy_pt);}
    summary {Moves the map by a distance in points.}
    description {
        The picture moves in the direction of the distance: a positive `dx_pt` moves it to the right, and a positive `dy_pt` moves it down. Give the movement of the finger or of the mouse since the last event. The bearing has no effect on the direction.

        The map repeats at longitude 180. It stops at the top and the bottom of the world.
    }
    argument dx_pt { summary {The distance to the right, in points.} }
    argument dy_pt { summary {The distance down, in points.} }
    code c {
        charttable_pan(ct, 40, 0);
    }
    see {charttable_fling charttable_zoom_toward}
    zig {
        synopsis {pub fn pan(self: *Map, dx_pt: f32, dy_pt: f32) void}
    }
}

command charttable_zoom_at {
    group {c:Camera}
    synopsis {void charttable_zoom_at(charttable *, double dzoom, float x_pt, float y_pt);}
    summary {Changes the zoom at once, and keeps one point of the view in place.}
    description {
        Use it for a pinch, with the change of each event. The call stops an ease of the zoom and a fling. For a button or a wheel, `charttable_zoom_toward` moves the zoom over some frames.
    }
    argument dzoom { summary {The change of the zoom level. A positive value zooms in, and 1 doubles the scale.} }
    argument x_pt { summary {The point that stays in place, in points from the left side of the view.} }
    argument y_pt { summary {The same, in points from the top.} }
    code c {
        /* A pinch that made the distance of the fingers 10 percent larger. */
        charttable_zoom_at(ct, log2(1.1), 400, 300);
    }
    see {charttable_zoom_toward charttable_set_zoom_range}
    zig {
        synopsis {pub fn zoomAt(self: *Map, dz: f64, x_pt: f32, y_pt: f32) void}
    }
}

command charttable_zoom_toward {
    group {c:Camera}
    synopsis {void charttable_zoom_toward(charttable *, double dzoom, float x_pt, float y_pt);}
    summary {Changes the zoom over the next frames, and keeps one point of the view in place.}
    description {
        The call sets a target, and each `charttable_tick` moves the zoom nearer to it. Each call adds to the target, so two calls with 1 zoom in by two levels. While the zoom moves, `charttable_needs_redraw` gives 1 and `charttable_idle` gives 0.
    }
    argument dzoom { summary {The change of the target zoom. A positive value zooms in.} }
    argument x_pt { summary {The point that stays in place, in points from the left side of the view.} }
    argument y_pt { summary {The same, in points from the top.} }
    code c {
        charttable_zoom_toward(ct, 1.0, 400, 300);
    }
    see {charttable_zoom_at charttable_tick}
    zig {
        synopsis {pub fn zoomToward(self: *Map, dz: f64, x_pt: f32, y_pt: f32) void}
    }
}

command charttable_fling {
    group {c:Camera}
    synopsis {void charttable_fling(charttable *, double vx, double vy);}
    summary {Starts a movement of the map that slows down.}
    description {
        Call it when the finger leaves the screen, with the speed of the finger. The directions are the directions of `charttable_pan`. Each `charttable_tick` moves the map and lowers the speed. The movement stops when the two speeds are at most 12 points for each second.

        The values 0 and 0 stop a movement. Do this when the finger touches the screen again.
    }
    argument vx { summary {The speed to the right, in points for each second.} }
    argument vy { summary {The speed down, in points for each second.} }
    code c {
        charttable_fling(ct, 900, -150);
        charttable_fling(ct, 0, 0);
    }
    see {charttable_pan charttable_tick}
    zig {
        synopsis {pub fn fling(self: *Map, vx: f64, vy: f64) void}
    }
}

command charttable_screen_to_geo {
    group {c:Camera}
    synopsis {void charttable_screen_to_geo(charttable *, float x_pt, float y_pt,
                              double *lon, double *lat);}
    summary {Gives the longitude and the latitude of a point of the view.}
    description {
        The result includes the bearing. A point above or below the world gives a latitude past 85.05 degrees. The size of the view comes from `charttable_resize`. When the handle is NULL, the call does not write the two values.
    }
    argument x_pt { summary {Points from the left side of the view.} }
    argument y_pt { summary {Points from the top of the view.} }
    argument lon { summary {Gets the longitude in degrees, from -180 to 180. NULL is allowed.} }
    argument lat { summary {Gets the latitude in degrees. NULL is allowed.} }
    code c {
        double lon, lat;
        charttable_screen_to_geo(ct, 400, 300, &lon, &lat);
    }
    see {charttable_geo_to_screen charttable_query}
    zig {
        synopsis {pub fn screenToWorld(self: Camera, px: f32, py: f32) Vec2}
        description {`screenToWorld` is a method of `charttable.camera.Camera`. It gives a point of the world, from 0 to 1. `charttable.camera.worldToLonLat` changes the point to degrees.}
        code {
            const at = charttable.camera.worldToLonLat(map.camera().screenToWorld(400, 300));
            std.debug.print("{d:.5} {d:.5}\n", .{ at.x, at.y });
        }
    }
}

command charttable_geo_to_screen {
    group {c:Camera}
    synopsis {void charttable_geo_to_screen(charttable *, double lon, double lat,
                              float *x_pt, float *y_pt);}
    summary {Gives the point of the view of a longitude and a latitude.}
    description {
        The result can be outside the view. When the map shows the area around longitude 180, the call gives the copy of the position that is nearest to the center. When the handle is NULL, the call does not write the two values.
    }
    argument lon { summary {The longitude in degrees.} }
    argument lat { summary {The latitude in degrees.} }
    argument x_pt { summary {Gets the points from the left side of the view. NULL is allowed.} }
    argument y_pt { summary {Gets the points from the top of the view. NULL is allowed.} }
    code c {
        float x, y;
        charttable_geo_to_screen(ct, -76.48, 38.98, &x, &y);
    }
    see {charttable_screen_to_geo}
    zig {
        synopsis {pub fn worldToScreen(self: Camera, w: Vec2) Vec2}
        description {`worldToScreen` is a method of `charttable.camera.Camera`. `charttable.camera.lonLatToWorld` gives its argument.}
        code {
            const p = map.camera().worldToScreen(charttable.camera.lonLatToWorld(-76.48, 38.98));
            std.debug.print("{d:.1} {d:.1}\n", .{ p.x, p.y });
        }
    }
}
