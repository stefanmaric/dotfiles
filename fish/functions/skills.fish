function skills --description 'Run the skills CLI, linking added skills into every Claude profile'
    if contains -- "$argv[1]" add a
        for profile in ~/.claude-personal ~/.claude-work
            env CLAUDE_CONFIG_DIR=$profile pnpx skills@latest $argv -g -a universal -a claude-code -y; or return
        end
    else
        pnpx skills@latest $argv
    end
end
