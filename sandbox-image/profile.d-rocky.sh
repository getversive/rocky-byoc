# Rocky sandbox (Fly Machines): the runner's global npm packages and the user's own tools live on the volume.
if [ "$(id -un 2>/dev/null)" = sprite ]; then
  export NPM_CONFIG_PREFIX=/home/sprite/.npm-global
  export PATH="/home/sprite/.npm-global/bin:/home/sprite/.local/bin:$PATH"
fi
