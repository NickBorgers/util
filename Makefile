.DEFAULT_GOAL := help

#help: @ List available tasks on this project
help: 
	@grep -E '[a-zA-Z\.\-]+:.*?@ .*$$' $(MAKEFILE_LIST)| tr -d '#' | sed -E 's/Makefile.//' | awk 'BEGIN {FS = ":.*?@ "}; {printf "\033[36m%-30s\033[0m %s\n", $$1, $$2}'

build:
	docker build -t onedrive-backup ./onedrive-backup/

#help: @ Run shell tests for the bootstrap installers
test:
	./tests/test_claude_skills.sh
	./tests/test_agent_clis.sh
	./tests/test_devcontainer_bootstrap.sh
	./tests/test_docker_runtime.sh
	./tests/test_gh_cli.sh
	./tests/test_agent_identity.sh
	./tests/test_claude_output_styles.sh
	./tests/test_claude_hooks.sh
