function letta --description 'Letta Code, run inside Alfred'"'"'s container on orchestra (Alfred preset): letta, letta cron list, letta mcp tools actual'
    ssh -t orchestra sudo -u containers XDG_RUNTIME_DIR=/run/user/900 \
        podman exec -it -e LETTA_AGENT_ID=agent-local-8bf804ca-00b9-4543-9aee-54df1b0a3f91 \
        alfred letta $argv
end
