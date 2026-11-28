FROM nginx:stable-alpine

# No host bind mount: the Actions checkout lives inside the runner's volume.
COPY nginx.conf /etc/nginx/conf.d/default.conf
