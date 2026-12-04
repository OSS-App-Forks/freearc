#!/bin/bash
# Generate deterministic multimedia test files for the MM/TTA codecs (runs inside the container).
#   D=/tmp/s2/src/d bash /s/mkwav.sh
# Creates: s16.wav (2ch 16-bit PCM), m8.wav (1ch 8-bit), s24.wav (2ch 24-bit),
#          f32.wav (2ch IEEE float), raw16s.bin (headerless 2ch 16-bit), bmp24.bmp (24-bit BMP)
D=${D:-/tmp/s2/src/d}
mkdir -p "$D" || exit 1
perl - "$D" <<'EOF'
use strict; use warnings;
my $d = shift;
srand(12345);
sub wav {
  my ($name, $fmt, $chan, $bits, $data) = @_;
  my $ba = $chan*$bits/8;
  my $hdr = pack("a4 V a4 a4 V v v V V v v a4 V",
                 "RIFF", 36+length($data), "WAVE", "fmt ", 16, $fmt, $chan, 44100, 44100*$ba, $ba, $bits,
                 "data", length($data));
  open(my $f, ">:raw", "$d/$name") or die "$name: $!"; print $f $hdr, $data; close $f;
}
sub sig { my ($i, $c) = @_;   # smooth signal + a bit of noise, in [-1,1)
  return 0.45*sin($i*0.031*(1+$c)) + 0.3*sin($i*0.0071+$c) + 0.05*(rand()-0.5); }
my $n = 300000;
my (@s16, @m8, @s24, @f32);
for my $i (0..$n-1) {
  for my $c (0..1) {
    my $v = sig($i, $c);
    push @s16, int($v*32000);
    push @s24, int($v*8000000);
    push @f32, $v;
  }
  push @m8, 128 + int(sig($i, 0)*120);
}
my $d16 = pack("s<*", @s16);
wav("s16.wav", 1, 2, 16, $d16);
wav("m8.wav",  1, 1,  8, pack("C*", @m8));
wav("s24.wav", 1, 2, 24, join("", map { substr(pack("l<", $_), 0, 3) } @s24));
wav("f32.wav", 3, 2, 32, pack("f<*", @f32));
open(my $r, ">:raw", "$d/raw16s.bin") or die; print $r $d16; close $r;
# 24-bit BMP, 512x384, smooth gradients + noise
my ($w, $h) = (512, 384);
my $row = $w*3; my $pad = (4 - $row % 4) % 4;
my $pix = "";
for my $y (0..$h-1) {
  for my $x (0..$w-1) {
    my $b = int(127 + 100*sin($x/37.0) + rand(8)) & 255;
    my $g = int(127 + 100*sin(($x+$y)/53.0) + rand(8)) & 255;
    my $rr = int(127 + 100*cos($y/29.0) + rand(8)) & 255;
    $pix .= pack("C3", $b, $g, $rr);
  }
  $pix .= "\0" x $pad;
}
my $bmp = pack("a2 V v v V", "BM", 54+length($pix), 0, 0, 54)
        . pack("V l l v v V V l l V V", 40, $w, $h, 1, 24, 0, length($pix), 2835, 2835, 0, 0) . $pix;
open(my $bf, ">:raw", "$d/bmp24.bmp") or die; print $bf $bmp; close $bf;
EOF
ls -la "$D"
