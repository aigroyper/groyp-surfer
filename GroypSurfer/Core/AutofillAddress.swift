import Foundation

/// A saved name, email, phone and address for filling forms (Chrome's Addresses and more).
/// Kept per profile in that profile's settings. Never sent anywhere; filled only when asked.
struct AutofillAddress: Codable, Identifiable, Equatable {
    var id = UUID()
    var givenName = ""
    var familyName = ""
    var organization = ""
    var email = ""
    var phone = ""
    var street1 = ""
    var street2 = ""
    var city = ""
    /// State, province or region.
    var region = ""
    var postalCode = ""
    var country = ""

    var fullName: String { [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " ") }

    var isEmpty: Bool { fields.values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }

    /// A one-line label for menus and the settings list.
    var summary: String {
        let parts = [fullName, street1, city, email].filter { !$0.isEmpty }
        return parts.isEmpty ? "Empty address" : parts.prefix(3).joined(separator: ", ")
    }

    /// Values keyed by the field kinds the fill script knows.
    var fields: [String: String] {
        [
            "name": fullName, "given": givenName, "family": familyName, "org": organization,
            "email": email, "tel": phone, "street": [street1, street2].filter { !$0.isEmpty }.joined(separator: "\n"),
            "line1": street1, "line2": street2, "city": city, "region": region,
            "postal": postalCode, "country": country,
        ]
    }
}

/// Fills an address into the page's visible, empty form fields. Runs in the browser's own
/// script world; values are passed as arguments, never spliced into script text. Card numbers,
/// passwords and hidden fields are never touched.
enum AutofillScript {
    static let fill = #"""
    const visible = el => {
      if (el.disabled || el.readOnly) return false;
      const r = el.getBoundingClientRect();
      const s = getComputedStyle(el);
      return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
    };
    const byAutocomplete = {
      'name': 'name', 'given-name': 'given', 'family-name': 'family', 'organization': 'org',
      'email': 'email', 'tel': 'tel', 'tel-national': 'tel', 'street-address': 'street',
      'address-line1': 'line1', 'address-line2': 'line2', 'address-level2': 'city',
      'address-level1': 'region', 'postal-code': 'postal', 'country': 'country', 'country-name': 'country'
    };
    const patterns = [
      ['email', /e-?mail/],
      ['tel', /phone|mobile|\btel\b|telephone/],
      ['given', /first.?name|given.?name|fname|forename/],
      ['family', /last.?name|family.?name|surname|lname/],
      ['org', /company|organi[sz]ation|business/],
      ['line2', /address.?(line)?.?2|apt|suite|unit|address2/],
      ['line1', /address.?(line)?.?1|street|address1|addr1|^address$/],
      ['city', /city|town|locality|address.?level.?2/],
      ['region', /state|province|region|county|address.?level.?1/],
      ['postal', /zip|postal|post.?code|postcode/],
      ['country', /country/],
      ['name', /full.?name|^name$|your.?name|\bname\b/],
    ];
    const blocked = /card|cc-|cvc|cvv|security.?code|expir|password|passwd|search|captcha|coupon|promo/;
    function labelText(el) {
      let text = [el.name, el.id, el.placeholder, el.getAttribute('aria-label') || ''].join(' ');
      if (el.id) { const l = document.querySelector(`label[for="${CSS.escape(el.id)}"]`); if (l) text += ' ' + l.innerText; }
      const wrap = el.closest('label'); if (wrap) text += ' ' + wrap.innerText;
      return text.toLowerCase();
    }
    function kindOf(el) {
      const ac = (el.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/).filter(t => !/^(section-|shipping|billing|home|work|mobile)/.test(t)).pop() || '';
      if (/^cc-|password|one-time-code|off$/.test(ac) && ac !== 'off') return null;
      if (byAutocomplete[ac]) return byAutocomplete[ac];
      if (el.type === 'email') return 'email';
      if (el.type === 'tel') return 'tel';
      const text = labelText(el);
      if (blocked.test(text)) return null;
      for (const [kind, re] of patterns) if (re.test(text)) return kind;
      return null;
    }
    function setValue(el, value) {
      el.focus();
      if (el.tagName === 'SELECT') {
        const want = value.toLowerCase();
        const option = Array.from(el.options).find(o => o.value.toLowerCase() === want || o.text.trim().toLowerCase() === want)
          || Array.from(el.options).find(o => want.length > 2 && o.text.trim().toLowerCase().startsWith(want));
        if (!option) return false;
        el.value = option.value;
      } else {
        const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, value);
      }
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
      el.blur();
      return true;
    }
    const textTypes = ['text', 'email', 'tel', '', 'search'];
    const fields = Array.from(document.querySelectorAll('input, select, textarea')).filter(el =>
      visible(el) && (el.tagName !== 'INPUT' || textTypes.includes((el.getAttribute('type') || '').toLowerCase()) || el.type === 'email' || el.type === 'tel'));
    // Prefer the form holding the focused field, so a page with two forms fills the right one.
    const focusedForm = document.activeElement && document.activeElement.form;
    const scope = focusedForm ? fields.filter(el => el.form === focusedForm) : fields;
    const kinds = new Set(scope.map(kindOf));
    let filled = 0;
    for (const el of scope) {
      let kind = kindOf(el);
      if (!kind) continue;
      // A form with first and last name boxes gets the parts, not the full name twice.
      if (kind === 'name' && kinds.has('given') && kinds.has('family')) continue;
      // A single street box gets both lines; a form with line 2 gets them separately.
      if (kind === 'street' && el.tagName === 'INPUT') kind = 'line1';
      if (kind === 'line1' && !kinds.has('line2') && values.line2) kind = 'line1+2';
      let value = kind === 'line1+2' ? [values.line1, values.line2].filter(Boolean).join(', ') : values[kind];
      if (!value || (el.value && el.tagName !== 'SELECT')) continue;
      if (setValue(el, value)) filled++;
    }
    return filled;
    """#
}
