module.exports = {
  plugins: [
    // swiper など CSS ネスト記法を含む依存を平坦化する。
    // Sprockets の Sass ベース CSS 圧縮器は "&" を含むセレクターを解析できないため、
    // ここで標準的なセレクターへ展開しておく。
    require('postcss-nesting'),
    require('autoprefixer')({ // 自動でベンダープレフィックスを付与
      "overrideBrowserslist": [ // 対象ブラウザの設定
        "last 2 versions"
      ]
    })
  ]
};
