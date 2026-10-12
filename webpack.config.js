const path = require("path");

module.exports = {
  entry: "./src/main.jsx",
  output: {
    path: path.resolve(__dirname, "app/static/js"),
    filename: "bundle.js",
    clean: true,
  },
  module: {
    rules: [
      {
        test: /\.jsx?$/,
        exclude: /node_modules/,
        use: "babel-loader",
      },
    ],
  },
  resolve: {
    extensions: [".js", ".jsx"],
  },
};
