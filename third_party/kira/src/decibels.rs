use std::ops::{Add, AddAssign, Sub, SubAssign};

use crate::{Value, tween::Tweenable};

#[derive(Debug, Clone, Copy, PartialEq, PartialOrd)]
#[cfg_attr(feature = "serde", derive(serde::Serialize, serde::Deserialize))]
#[cfg_attr(feature = "serde", serde(transparent))]
/// Represents a change in volume.
///
/// Higher values increase the volume and lower values decrease it.
/// Setting the volume of a sound to -60dB or lower makes it silent.
pub struct Decibels(pub f32);

impl Decibels {
	/// The minimum decibel value at which a sound is considered
	/// silent.
	pub const SILENCE: Self = Self(-60.0);
	/// The decibel value that produces no change in volume.
	pub const IDENTITY: Self = Self(0.0);

	/// Converts decibels to amplitude, a linear volume measurement.
	///
	/// This returns a number from `0.0`-`1.0` that you can multiply
	/// a singal by to change its volume.
	#[inline]
	pub fn as_amplitude(self) -> f32 {
		// adding a special case for db == 0.0 improves
		// performance in the sound playback benchmarks
		// by about 7%
		if self == Self(0.0) {
			return 1.0;
		}
		if self <= Self::SILENCE {
			return 0.0;
		}
		// Fast inline 10^(dB/20) = 2^(dB * log2(10) / 20) avoiding libm `powf` per sample.
		// Over (-60, 700] dB, `x` stays in (-10, 117), so `k + 127` is always a normal
		// positive f32 exponent and the degree-6 Taylor polynomial on |u| <= ln(2)/2 has
		// relative error < 2e-7 (< 1 ULP for 24-bit audio).
		if self.0 <= 700.0 {
			const DB_TO_LOG2: f32 = std::f32::consts::LOG2_10 / 20.0;
			let x = self.0 * DB_TO_LOG2;
			let k = x.round();
			let u = (x - k) * std::f32::consts::LN_2;
			let poly = 1.0
				+ u * (1.0
					+ u * (0.5
						+ u * ((1.0 / 6.0)
							+ u * ((1.0 / 24.0)
								+ u * ((1.0 / 120.0) + u * (1.0 / 720.0))))));
			let scale = f32::from_bits(((k as i32 + 127) as u32) << 23);
			return scale * poly;
		}
		10.0f32.powf(self.0 / 20.0)
	}
}

impl Default for Decibels {
	fn default() -> Self {
		Self::IDENTITY
	}
}

impl Tweenable for Decibels {
	fn interpolate(a: Self, b: Self, amount: f64) -> Self {
		Self(Tweenable::interpolate(a.0, b.0, amount))
	}
}

impl From<f32> for Decibels {
	fn from(value: f32) -> Self {
		Self(value)
	}
}

impl From<f32> for Value<Decibels> {
	fn from(value: f32) -> Self {
		Value::Fixed(Decibels(value))
	}
}

impl From<Decibels> for Value<Decibels> {
	fn from(value: Decibels) -> Self {
		Value::Fixed(value)
	}
}

impl Add<Decibels> for Decibels {
	type Output = Decibels;

	fn add(self, rhs: Decibels) -> Self::Output {
		Self(self.0 + rhs.0)
	}
}

impl AddAssign<Decibels> for Decibels {
	fn add_assign(&mut self, rhs: Decibels) {
		self.0 += rhs.0;
	}
}

impl Sub<Decibels> for Decibels {
	type Output = Decibels;

	fn sub(self, rhs: Decibels) -> Self::Output {
		Self(self.0 - rhs.0)
	}
}

impl SubAssign<Decibels> for Decibels {
	fn sub_assign(&mut self, rhs: Decibels) {
		self.0 -= rhs.0;
	}
}

#[cfg(test)]
#[test]
#[allow(clippy::float_cmp)]
fn test() {
	/// A table of dB values to the corresponding amplitudes.
	// Data gathered from https://www.silisoftware.com/tools/db.php
	const TEST_CALCULATIONS: [(Decibels, f32); 6] = [
		(Decibels::IDENTITY, 1.0),
		(Decibels(3.0), 1.4125376),
		(Decibels(12.0), 3.9810717),
		(Decibels(-3.0), 0.70794576),
		(Decibels(-12.0), 0.25118864),
		(Decibels::SILENCE, 0.0),
	];

	for (decibels, amplitude) in TEST_CALCULATIONS {
		assert!((decibels.as_amplitude() - amplitude).abs() < 0.00001);
	}

	// test some special cases
	assert_eq!((Decibels::SILENCE - Decibels(100.0)).as_amplitude(), 0.0);

	// Sweep (-60, +24] dB against libm powf: max relative error < 1e-6.
	for step in -5999..=2400 {
		let db = step as f32 * 0.01;
		let fast = Decibels(db).as_amplitude();
		let exact = 10.0f32.powf(db / 20.0);
		let rel = (fast - exact).abs() / exact;
		assert!(rel < 1e-6, "db={db}: fast={fast} exact={exact} rel={rel}");
	}
}
