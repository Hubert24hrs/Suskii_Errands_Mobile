export default {
  plugins: {
    tailwindcss: {},
    // The browserslist in package.json is for the scripts. Autoprefixer would read it too, so it
    // is told to stay with its own default.
    autoprefixer: { overrideBrowserslist: ['defaults'] },
  },
};
