function code-colibri
    set -l coli "$HOME/Downloads/colibri/c/coli"
    set -l api "http://127.0.0.1:8000"

    # 1. Start Colibri if its API isn't responding
    if not curl -fsS "$api/v1/models" >/dev/null 2>&1
        echo "Starting Colibri..."
        "$coli" start

        set -l ready 0
        for i in (seq 1 180)
            if curl -fsS "$api/v1/models" >/dev/null 2>&1
                set ready 1
                break
            end
            sleep 1
        end

        if test $ready -ne 1
            echo "Colibri failed to start."
            "$coli" logs
            return 1
        end
    else
        echo "Colibri is already running."
    end

    # 2. Configure coding agents
    set -gx LITTLE_CODER_SUBCODER_CONCURRENCY 2

    # 3. Launch Little Coder
    echo "Colibri API ready."
    echo "Connecting MCP and coding agents..."

    little-coder --provider colibri --model qwen3-coder-30b-a3b-colibri
end
