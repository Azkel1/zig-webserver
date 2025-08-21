# zig-webserver

A barebones web server in Zig. It currently supports serving static files and includes config parsing although it is not used for anything. The static files are embedded into the executable using [@embed]().

> [!CAUTION]static files are embedded into the executable using [@embed](https://ziglang.org/documentation/master/#embedFile).
> This project is just a barebones side project to experiment with Zig, it is **NOT** designed for production use.
