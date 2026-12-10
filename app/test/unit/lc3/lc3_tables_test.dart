import 'package:flutter_test/flutter_test.dart';

import 'package:omi/utils/audio/lc3/lc3_tables.dart';

/// Spot values below were copied by hand from liblc3 1.1.3 `src/tables.c`.
void main() {
  // The twiddles are computed, tables.c prints them with 8 significant digits.
  Matcher printed(double value) => closeTo(value, 5e-8);

  test('frame geometry for 16 kHz, 10 ms', () {
    expect(lc3Ns, 160);
    expect(lc3Ne, 160);
    expect(lc3Nd, 100);
    expect(lc3Nh, 320);
    expect(lc3NeOfBandwidth, [80, 160]);
  });

  test('fft twiddles', () {
    expect(lc3FftTwiddlesBf2.map((t) => t.length), [10, 20, 40, 80]);

    final t10 = lc3FftTwiddlesBf2[0];
    expect(t10[0], 1.0);
    expect(t10[2], printed(8.0901699e-01));
    expect(t10[3], printed(-5.8778525e-01));
    expect(t10[8], printed(-8.0901699e-01));

    final t20 = lc3FftTwiddlesBf2[1];
    expect(t20[2], printed(9.5105652e-01));
    expect(t20[3], printed(-3.0901699e-01));
    expect(t20[11], printed(-1.0000000e+00));

    final t40 = lc3FftTwiddlesBf2[2];
    expect(t40[2], printed(9.8768834e-01));
    expect(t40[3], printed(-1.5643447e-01));
    expect(t40[7], printed(-4.5399050e-01));

    final t80 = lc3FftTwiddlesBf2[3];
    expect(t80[2], printed(9.9691733e-01));
    expect(t80[3], printed(-7.8459096e-02));
    expect(t80[10], printed(9.2387953e-01));
  });

  test('mdct rotation twiddles', () {
    expect(lc3MdctRot.length, 160);
    expect(lc3MdctRot[0], printed(3.3436915e-01));
    expect(lc3MdctRot[1], printed(8.2066700e-04));
    expect(lc3MdctRot[19], printed(5.9588738e-02));
    expect(lc3MdctRot[158], printed(5.7443922e-03));
    expect(lc3MdctRot[159], printed(3.3432081e-01));
  });

  test('mdct window', () {
    expect(lc3MdctWin.length, lc3Ns + lc3Nd);
    expect(lc3MdctWin[0], -4.61989875e-04);
    expect(lc3MdctWin[3], -2.59710692e-03);
    expect(lc3MdctWin[248], 2.28528397e-01);
    expect(lc3MdctWin[259], 6.75812489e-03);
  });

  test('band limits', () {
    expect(lc3BandLim.length, lc3NumBands + 1);
    expect(lc3BandLim[0], 0);
    expect(lc3BandLim[29], 30);
    expect(lc3BandLim[54], 101);
    expect(lc3BandLim[64], 160);
  });

  test('sns codebooks', () {
    expect(lc3SnsLfcb.length, 32 * 8);
    expect(lc3SnsLfcb[0], 2.26283366e+00);
    expect(lc3SnsLfcb[15], -1.11689987e+00);
    expect(lc3SnsLfcb[255], 1.27232673e+00);

    expect(lc3SnsHfcb.length, 32 * 8);
    expect(lc3SnsHfcb[0], 2.32028419e-01);
    expect(lc3SnsHfcb[7], -2.53286398e+00);
    expect(lc3SnsHfcb[248], -4.22460548e-01);
  });

  test('sns gains and enumeration offsets', () {
    expect(lc3SnsVqGains.map((g) => g.length), [2, 4, 4, 8]);
    expect(lc3SnsVqGains[0][1], 12054 / 4096);
    expect(lc3SnsVqGains[1][3], 21014 / 4096);
    expect(lc3SnsVqGains[3][7], 19882 / 4096);

    expect(lc3SnsMpvqOffsets.length, 16 * 11);
    expect(lc3SnsMpvqOffsets[11 * 1 + 10], 19);
    expect(lc3SnsMpvqOffsets[11 * 5 + 9], 13073);
    expect(lc3SnsMpvqOffsets[11 * 15 + 10], 89129247);
  });

  test('tns models', () {
    expect(lc3TnsOrderModels.length, 2 * 2 * lc3AcModelSymbols);
    expect(lc3TnsOrderModels.sublist(6, 8), [35, 54]);
    expect(lc3TnsOrderModels.sublist(32, 34), [1024, 0]);
    expect(lc3TnsOrderModels.sublist(48, 50), [839, 185]);

    expect(lc3TnsCoeffsModels.length, 8 * 2 * lc3AcModelSymbols);
    expect(lc3TnsCoeffsModels.sublist(16, 18), [409, 159]);
    expect(lc3TnsCoeffsModels.sublist(218, 220), [19, 281]);
    expect(lc3TnsCoeffsModels.sublist(256, 258), [309, 682]);
  });

  test('ltpf filter coefficients', () {
    expect(lc3LtpfCnum.length, 4 * 4);
    expect(lc3LtpfCnum[0], 6.02361821e-01);
    expect(lc3LtpfCnum[6], -1.59492828e-02);
    expect(lc3LtpfCnum[12], 5.94241012e-01);

    expect(lc3LtpfCden.length, 4 * 4);
    expect(lc3LtpfCden[1], 5.83527575e-01);
    expect(lc3LtpfCden[7], 6.69885837e-03);
    expect(lc3LtpfCden[9], 4.59220930e-01);
  });

  test('spectrum lookup and models', () {
    expect(lc3SpectrumLookup.length, 2 * 2 * 256 * 4);
    expect(lc3SpectrumLookup.sublist(0, 8), [1, 13, 0, 0, 39, 13, 0, 0]);
    expect(lc3SpectrumLookup.sublist(2044, 2052), [34, 0, 0, 0, 31, 16, 60, 13]);
    expect(lc3SpectrumLookup.sublist(4092), [19, 37, 60, 0]);

    expect(lc3SpectrumModels.length, 64 * 2 * lc3AcModelSymbols);
    expect(lc3SpectrumModels.sublist(4, 6), [2, 175]);
    expect(lc3SpectrumModels.sublist(66, 68), [341, 683]);
    expect(lc3SpectrumModels.sublist(2174), [928, 96]);
    expect(lc3SpectrumLookup.every((model) => model < 64), isTrue);
  });

  test('every arithmetic coder model is cumulative over 1024', () {
    for (final models in [lc3TnsOrderModels, lc3TnsCoeffsModels, lc3SpectrumModels]) {
      for (var m = 0; m < models.length; m += 2 * lc3AcModelSymbols) {
        var low = 0;
        for (var s = 0; s < lc3AcModelSymbols; s++) {
          expect(models[m + 2 * s], low, reason: 'model at $m, symbol $s');
          low += models[m + 2 * s + 1];
        }
        expect(low, 1024, reason: 'model at $m');
      }
    }
  });
}
