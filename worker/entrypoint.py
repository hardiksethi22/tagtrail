import sys

if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--apple":
        sys.argv.pop(1)
        from worker.apple_main import main
    else:
        from worker.__main__ import main
    raise SystemExit(main())
