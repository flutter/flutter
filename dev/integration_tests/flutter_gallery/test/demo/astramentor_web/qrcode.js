/* ==========================================================================
   AstraMentor AI — Zero-Dependency Offline QR Code Generator (V1-V10, ECC-M)
   Generates scannable NPCI UPI QR codes directly onto HTML5 <canvas>.
   ========================================================================== */

(function (root) {
  // GF(256) with primitive polynomial 0x11D
  const EXP = new Uint8Array(512);
  const LOG = new Uint8Array(256);
  {
    let x = 1;
    for (let i = 0; i < 255; i++) {
      EXP[i] = x;
      LOG[x] = i;
      x <<= 1;
      if (x & 0x100) x ^= 0x11d;
    }
    for (let i = 255; i < 512; i++) EXP[i] = EXP[i - 255];
  }

  function gfMul(a, b) {
    if (a === 0 || b === 0) return 0;
    return EXP[LOG[a] + LOG[b]];
  }

  function rsGeneratorPoly(degree) {
    let poly = [1];
    for (let i = 0; i < degree; i++) {
      const next = new Array(poly.length + 1).fill(0);
      const factor = EXP[i];
      for (let j = 0; j < poly.length; j++) {
        next[j] ^= poly[j];
        next[j + 1] ^= gfMul(poly[j], factor);
      }
      poly = next;
    }
    return poly;
  }

  function rsRemainder(data, ecLen) {
    const gen = rsGeneratorPoly(ecLen);
    const res = new Uint8Array(data.length + ecLen);
    res.set(data);
    for (let i = 0; i < data.length; i++) {
      const coef = res[i];
      if (coef !== 0) {
        for (let j = 0; j < gen.length; j++) {
          res[i + j] ^= gfMul(gen[j], coef);
        }
      }
    }
    return res.slice(data.length);
  }

  // Versions 1..10 at ECC Level M: [totalDataBytes, ecPerBlock, blocks: [[count, dataLen], ...], alignCenters]
  const VERSIONS_M = [
    null,
    { maxBytes: 14, totalData: 16, ecLen: 10, blocks: [[1, 16]], align: [] },
    { maxBytes: 26, totalData: 28, ecLen: 16, blocks: [[1, 28]], align: [6, 18] },
    { maxBytes: 42, totalData: 44, ecLen: 26, blocks: [[1, 44]], align: [6, 22] },
    { maxBytes: 62, totalData: 64, ecLen: 18, blocks: [[2, 32]], align: [6, 26] },
    { maxBytes: 84, totalData: 86, ecLen: 24, blocks: [[2, 43]], align: [6, 30] },
    { maxBytes: 106, totalData: 108, ecLen: 16, blocks: [[4, 27]], align: [6, 34] },
    { maxBytes: 122, totalData: 124, ecLen: 18, blocks: [[4, 31]], align: [6, 22, 38] },
    { maxBytes: 152, totalData: 154, ecLen: 22, blocks: [[2, 38], [2, 39]], align: [6, 24, 42] },
    { maxBytes: 180, totalData: 182, ecLen: 22, blocks: [[3, 36], [2, 37]], align: [6, 26, 46] },
    { maxBytes: 213, totalData: 216, ecLen: 26, blocks: [[4, 43], [1, 44]], align: [6, 28, 50] }
  ];

  function bchDigit(data) {
    let digit = 0;
    while (data !== 0) {
      digit++;
      data >>>= 1;
    }
    return digit;
  }

  function getFormatBits(mask) {
    // ECC Level M = 00 -> (0 << 3) | mask
    const data = (0 << 3) | mask;
    let d = data << 10;
    const g15 = 0x537;
    while (bchDigit(d) - bchDigit(g15) >= 0) {
      d ^= g15 << (bchDigit(d) - bchDigit(g15));
    }
    return ((data << 10) | d) ^ 0x5412;
  }

  function getVersionBits(ver) {
    let d = ver << 12;
    const g18 = 0x1f25;
    while (bchDigit(d) - bchDigit(g18) >= 0) {
      d ^= g18 << (bchDigit(d) - bchDigit(g18));
    }
    return (ver << 12) | d;
  }

  function encodeDataBits(bytes, verSpec) {
    const bits = [];
    const pushBits = (val, len) => {
      for (let i = len - 1; i >= 0; i--) bits.push((val >>> i) & 1);
    };

    // Byte mode: 0100, count (8 bits for V1-9, 16 bits for V10)
    pushBits(0b0100, 4);
    pushBits(bytes.length, verSpec.countBits);
    for (const b of bytes) pushBits(b, 8);

    const targetBits = verSpec.totalData * 8;
    const term = Math.min(4, targetBits - bits.length);
    pushBits(0, term);
    while (bits.length % 8 !== 0) bits.push(0);

    const padBytes = [0xec, 0x11];
    let p = 0;
    while (bits.length < targetBits) {
      pushBits(padBytes[p % 2], 8);
      p++;
    }

    const codewords = new Uint8Array(verSpec.totalData);
    for (let i = 0; i < verSpec.totalData; i++) {
      let byte = 0;
      for (let b = 0; b < 8; b++) byte = (byte << 1) | bits[i * 8 + b];
      codewords[i] = byte;
    }

    // Split into blocks, compute RS, and interleave
    const dataBlocks = [];
    const ecBlocks = [];
    let offset = 0;
    for (const [count, len] of verSpec.blocks) {
      for (let c = 0; c < count; c++) {
        const blk = codewords.slice(offset, offset + len);
        offset += len;
        dataBlocks.push(blk);
        ecBlocks.push(rsRemainder(blk, verSpec.ecLen));
      }
    }

    const finalBytes = [];
    const maxDataLen = Math.max(...dataBlocks.map((b) => b.length));
    for (let i = 0; i < maxDataLen; i++) {
      for (const blk of dataBlocks) {
        if (i < blk.length) finalBytes.push(blk[i]);
      }
    }
    for (let i = 0; i < verSpec.ecLen; i++) {
      for (const blk of ecBlocks) {
        finalBytes.push(blk[i]);
      }
    }
    return finalBytes;
  }

  function buildMatrix(version, spec, finalBytes, mask) {
    const size = version * 4 + 17;
    const mod = Array.from({ length: size }, () => new Int8Array(size).fill(-1));
    const isFunc = Array.from({ length: size }, () => new Uint8Array(size));

    const setFunc = (r, c, val) => {
      if (r >= 0 && r < size && c >= 0 && c < size) {
        mod[r][c] = val ? 1 : 0;
        isFunc[r][c] = 1;
      }
    };

    const drawFinder = (tr, tc) => {
      for (let r = -1; r <= 7; r++) {
        for (let c = -1; c <= 7; c++) {
          const rr = tr + r;
          const cc = tc + c;
          if (rr < 0 || rr >= size || cc < 0 || cc >= size) continue;
          const on =
            (r >= 0 && r <= 6 && (c === 0 || c === 6)) ||
            (c >= 0 && c <= 6 && (r === 0 || r === 6)) ||
            (r >= 2 && r <= 4 && c >= 2 && c <= 4);
          setFunc(rr, cc, on);
        }
      }
    };

    drawFinder(0, 0);
    drawFinder(0, size - 7);
    drawFinder(size - 7, 0);

    // Timing patterns
    for (let i = 8; i < size - 8; i++) {
      setFunc(6, i, i % 2 === 0);
      setFunc(i, 6, i % 2 === 0);
    }

    // Alignment patterns
    const centers = spec.align;
    for (const r of centers) {
      for (const c of centers) {
        if (isFunc[r][c]) continue;
        for (let dr = -2; dr <= 2; dr++) {
          for (let dc = -2; dc <= 2; dc++) {
            const on = Math.max(Math.abs(dr), Math.abs(dc)) !== 1;
            setFunc(r + dr, c + dc, on);
          }
        }
      }
    }

    // Dark module
    setFunc(size - 8, 8, 1);

    // Reserve format areas
    for (let i = 0; i < 9; i++) {
      if (i !== 6) {
        isFunc[8][i] = 1;
        isFunc[i][8] = 1;
      }
    }
    for (let i = 0; i < 8; i++) {
      isFunc[8][size - 1 - i] = 1;
      if (i < 7) isFunc[size - 1 - i][8] = 1;
    }

    // Version info for V7+
    if (version >= 7) {
      const vBits = getVersionBits(version);
      for (let i = 0; i < 18; i++) {
        const bit = (vBits >>> i) & 1;
        const r = Math.floor(i / 3);
        const c = size - 11 + (i % 3);
        setFunc(r, c, bit);
        setFunc(c, r, bit);
      }
    }

    // Place data bits in zigzag
    let byteIdx = 0;
    let bitIdx = 7;
    const nextBit = () => {
      if (byteIdx >= finalBytes.length) return 0;
      const b = (finalBytes[byteIdx] >>> bitIdx) & 1;
      bitIdx--;
      if (bitIdx < 0) {
        bitIdx = 7;
        byteIdx++;
      }
      return b;
    };

    const maskFn = (r, c) => {
      switch (mask) {
        case 0: return (r + c) % 2 === 0;
        case 1: return r % 2 === 0;
        case 2: return c % 3 === 0;
        case 3: return (r + c) % 3 === 0;
        case 4: return (Math.floor(r / 2) + Math.floor(c / 3)) % 2 === 0;
        case 5: return ((r * c) % 2) + ((r * c) % 3) === 0;
        case 6: return (((r * c) % 2) + ((r * c) % 3)) % 2 === 0;
        case 7: return (((r + c) % 2) + ((r * c) % 3)) % 2 === 0;
        default: return false;
      }
    };

    let dirUp = true;
    for (let col = size - 1; col > 0; col -= 2) {
      if (col === 6) col--;
      for (let step = 0; step < size; step++) {
        const r = dirUp ? size - 1 - step : step;
        for (let dc = 0; dc < 2; dc++) {
          const c = col - dc;
          if (!isFunc[r][c]) {
            const bit = nextBit();
            mod[r][c] = bit ^ (maskFn(r, c) ? 1 : 0);
          }
        }
      }
      dirUp = !dirUp;
    }

    // Write format info
    const fBits = getFormatBits(mask);
    for (let i = 0; i < 15; i++) {
      const bit = (fBits >>> i) & 1;
      if (i < 6) mod[i][8] = bit;
      else if (i < 8) mod[i + 1][8] = bit;
      else mod[size - 15 + i][8] = bit;

      if (i < 8) mod[8][size - 1 - i] = bit;
      else if (i < 9) mod[8][15 - i] = bit;
      else mod[8][14 - i] = bit;
    }

    return mod;
  }

  function penaltyScore(mod) {
    const n = mod.length;
    let score = 0;
    for (let r = 0; r < n; r++) {
      let run = 1;
      for (let c = 1; c < n; c++) {
        if (mod[r][c] === mod[r][c - 1]) run++;
        else {
          if (run >= 5) score += 3 + (run - 5);
          run = 1;
        }
      }
      if (run >= 5) score += 3 + (run - 5);
    }
    for (let c = 0; c < n; c++) {
      let run = 1;
      for (let r = 1; r < n; r++) {
        if (mod[r][c] === mod[r - 1][c]) run++;
        else {
          if (run >= 5) score += 3 + (run - 5);
          run = 1;
        }
      }
      if (run >= 5) score += 3 + (run - 5);
    }
    for (let r = 0; r < n - 1; r++) {
      for (let c = 0; c < n - 1; c++) {
        const s = mod[r][c] + mod[r][c + 1] + mod[r + 1][c] + mod[r + 1][c + 1];
        if (s === 0 || s === 4) score += 3;
      }
    }
    return score;
  }

  function generateMatrix(text) {
    const encoder = typeof TextEncoder !== "undefined" ? new TextEncoder() : null;
    const bytes = encoder
      ? Array.from(encoder.encode(String(text)))
      : Array.from(Buffer.from(String(text), "utf8"));

    let version = -1;
    for (let v = 1; v <= 10; v++) {
      const cap = v === 10 ? 211 : VERSIONS_M[v].maxBytes;
      if (bytes.length <= cap) {
        version = v;
        break;
      }
    }
    if (version < 0) throw new Error("UPI QR payload too long");

    const spec = { ...VERSIONS_M[version], countBits: version >= 10 ? 16 : 8 };
    const finalBytes = encodeDataBits(bytes, spec);

    let bestMat = null;
    let bestScore = Infinity;
    for (let mask = 0; mask < 8; mask++) {
      const mat = buildMatrix(version, spec, finalBytes, mask);
      const sc = penaltyScore(mat);
      if (sc < bestScore) {
        bestScore = sc;
        bestMat = mat;
      }
    }
    return bestMat;
  }

  function renderToCanvas(canvas, text, pxSize = 210) {
    const mat = generateMatrix(text);
    const n = mat.length;
    const quiet = 3;
    const total = n + quiet * 2;
    const scale = Math.max(2, Math.floor(pxSize / total));
    const dim = total * scale;

    canvas.width = dim;
    canvas.height = dim;
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "#ffffff";
    ctx.fillRect(0, 0, dim, dim);
    ctx.fillStyle = "#090d16";

    for (let r = 0; r < n; r++) {
      for (let c = 0; c < n; c++) {
        if (mat[r][c] === 1) {
          ctx.fillRect((c + quiet) * scale, (r + quiet) * scale, scale, scale);
        }
      }
    }
  }

  const QR = { generateMatrix, renderToCanvas };
  if (typeof module !== "undefined" && module.exports) module.exports = QR;
  if (root) root.ASTRA_QR = QR;
})(typeof window !== "undefined" ? window : globalThis);
