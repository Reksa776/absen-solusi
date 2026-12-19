module.exports = {
  apps: [
    {
      name: "absen-web",
      script: "server.mjs",
      cwd: `${__dirname}/apps/web`,
      exec_mode: "fork",
      instances: 1,
      autorestart: true,
      watch: false,
      max_restarts: 10,
      restart_delay: 3000,
      time: true,
      env: {
        NODE_ENV: "production",
        HOSTNAME: "0.0.0.0",
        PORT: "3000",
      },
    },
    {
      name: "absen-worker",
      script: "dist/index.js",
      cwd: `${__dirname}/apps/worker`,
      exec_mode: "fork",
      instances: 1,
      autorestart: true,
      watch: false,
      max_restarts: 10,
      restart_delay: 3000,
      time: true,
      env: {
        NODE_ENV: "production",
      },
    },
  ],
};
