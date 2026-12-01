// Catches real mistakes (invalid syntax, unknown properties, typos in values) without enforcing a style.
export default {
  extends: ['stylelint-config-recommended'],
  rules: {
    // The theme overrides Redmine's own CSS on purpose: rules are grouped by component, not by specificity,
    // and a page file may repeat a selector to adjust a shared component. Revisit with proposal 7 (@layer).
    'no-descending-specificity': null,
    // One rule per selector within a file (and within the same @media / @container). Where a second rule
    // has to come later for the cascade, disable the check on that line and say why next to it.
    'no-duplicate-selectors': true,
    // Redmine's markup still emits <tt> and <strike>, so the theme has to style them.
    'selector-no-deprecated': null,
    // `clip` is part of the visually-hidden pattern and still needed for older engines.
    'property-no-deprecated': [true, { ignoreProperties: ['clip'] }],
    // No raw colours in feature CSS: every colour is a token from 00-tokens.css (DESIGN.md §1, §7).
    // transparent and currentColor stay allowed.
    'color-no-hex': true,
    'color-named': 'never',
    'function-disallowed-list': ['rgb', 'rgba', 'hsl', 'hsla', 'hwb', 'lab', 'lch', 'oklab', 'oklch', 'color'],
  },
  overrides: [
    {
      // the only place where colour values are written
      files: ['src/css/00-tokens.css'],
      rules: { 'color-no-hex': null, 'color-named': null, 'function-disallowed-list': null },
    },
  ],
};
