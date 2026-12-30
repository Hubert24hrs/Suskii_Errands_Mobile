export default {
  plugins: {
    tailwindcss: {},
    // The browserslist in the root package.json is for the scripts. Autoprefixer would read it too,
    // so it is told to stay with its own default.
    autoprefixer: { overrideBrowserslist: ['defaults'] },
  },
};
