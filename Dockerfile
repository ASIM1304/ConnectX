# Build the web app first (1-build-web.bat), then: docker build -t connectx .
# Settings come from the environment (DATABASE_URL, JWT_SECRET ...), never from the image.
FROM node:22-alpine
WORKDIR /app/backend
COPY backend/package*.json ./
RUN npm install --omit=dev
COPY backend/ ./
COPY mobile/build/web /app/mobile/build/web
USER node
EXPOSE 5000
HEALTHCHECK CMD wget -qO- "http://127.0.0.1:${PORT:-5000}/health" || exit 1
CMD ["node", "server.js"]
