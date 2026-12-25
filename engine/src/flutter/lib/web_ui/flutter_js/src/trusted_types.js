// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/**
 * The policies created so far, by name. A page whose CSP lists policy names
 * without 'allow-duplicates' rejects a second policy with the same name.
 * @type {Map<String, {validPatterns: ?[RegExp], policy: TrustedTypePolicy}>}
 */
const createdPolicies = new Map();

/**
 * Handles the creation of a TrustedTypes `policy` that validates URLs based
 * on an (optional) incoming array of RegExes.
 */
export class FlutterTrustedTypesPolicy {
  /**
   * Constructs the policy, or reuses the one created earlier with the same
   * `policyName` and the same `validPatterns` array. A different array creates
   * a new policy, which throws if the page's CSP doesn't allow duplicates.
   * @param {[RegExp]} validPatterns the patterns to test URLs
   * @param {String} policyName the policy name (optional)
   */
  constructor(validPatterns, policyName = "flutter-js") {
    const patterns = validPatterns || [
      /\.js$/,
      /\.mjs$/,
    ];
    if (window.trustedTypes) {
      const created = createdPolicies.get(policyName);
      if (created && created.validPatterns === validPatterns) {
        this.policy = created.policy;
        return;
      }
      this.policy = trustedTypes.createPolicy(policyName, {
        createScriptURL: function (url) {
          // Return blob urls without manipulating them
          if (url.startsWith('blob:')) {
            return url;
          }
          // Validate other urls
          const parsed = new URL(url, window.location);
          const file = parsed.pathname.split("/").pop();
          const matches = patterns.some((pattern) => pattern.test(file));
          if (matches) {
            return parsed.toString();
          }
          console.error(
            "URL rejected by TrustedTypes policy",
            policyName, ":", url, "(download prevented)");
        }
      });
      createdPolicies.set(policyName, { validPatterns, policy: this.policy });
    }
  }
}
