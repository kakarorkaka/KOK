FROM node:20-alpine

WORKDIR /app

COPY package.json server.mjs ./

RUN mkdir -p /data && chown node:node /data

ENV NODE_ENV=production
ENV HOST=0.0.0.0
ENV PORT=8787
ENV USAGE_FILE=/data/usage.json

USER node

EXPOSE 8787

CMD ["node", "server.mjs"]
