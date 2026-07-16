/++
	statewage — U.S. take-home pay math in pure D.

	A paycheck is gross pay minus a stack of taxes. This library implements the
	federal side exactly (2025 brackets and FICA) and gives a simple flat-rate
	estimate for state income tax, then rolls everything up into the number
	workers actually care about: net take-home pay.

	$(UL
		$(LI `federalIncomeTax` — progressive 2025 brackets, single or married,
		     after the standard deduction.)
		$(LI `ficaTax` — Social Security (6.2% up to the wage base) plus Medicare
		     (1.45%, plus the 0.9% Additional Medicare surtax over the threshold).)
		$(LI `stateIncomeTax` — a flat-rate state estimate (0% models the nine
		     no-income-tax states).)
		$(LI `takeHomePay` — gross wages in, annual net pay out, with a breakdown.)
		$(LI `hourlyToAnnual` / `annualToHourly` — wage-basis conversions.))

	All figures use the IRS 2025 tax year. Everything is `@safe pure` and
	dependency-free. The model mirrors the calculators at https://statewage.com.

	License: MIT
+/
module statewage;

import std.math : isFinite;

/// IRS 2025 tax-year constants used across the module (source: IRS 2025
/// inflation adjustments; FICA rates and wage base per SSA 2025).
enum taxYear = 2025;

/// Filing status. Only the two most common statuses are modelled; head of
/// household and married-filing-separately are out of scope.
enum FilingStatus
{
	single, /// Unmarried / single filer.
	married /// Married filing jointly.
}

/// 2025 standard deduction by filing status (USD).
double standardDeduction(FilingStatus status) @safe pure nothrow @nogc
{
	final switch (status)
	{
		case FilingStatus.single:  return 15_000.0;
		case FilingStatus.married: return 30_000.0;
	}
}

/++
	A single marginal tax bracket: income above `floor` (up to the next
	bracket's floor) is taxed at `rate`.
+/
private struct Bracket
{
	double floor; /// Lower bound of taxable income for this bracket (USD).
	double rate;  /// Marginal rate applied within the bracket (fraction).
}

// 2025 federal ordinary-income brackets, taxable-income floors in USD.
private static immutable Bracket[7] singleBrackets = [
	Bracket(0.0,        0.10),
	Bracket(11_925.0,   0.12),
	Bracket(48_475.0,   0.22),
	Bracket(103_350.0,  0.24),
	Bracket(197_300.0,  0.32),
	Bracket(250_525.0,  0.35),
	Bracket(626_350.0,  0.37),
];

private static immutable Bracket[7] marriedBrackets = [
	Bracket(0.0,        0.10),
	Bracket(23_850.0,   0.12),
	Bracket(96_950.0,   0.22),
	Bracket(206_700.0,  0.24),
	Bracket(394_600.0,  0.32),
	Bracket(501_050.0,  0.35),
	Bracket(751_600.0,  0.37),
];

/++
	Federal income tax on a given gross wage income for the 2025 tax year.

	Taxable income is `grossWages - standardDeduction(status)`, floored at zero,
	then taxed through the progressive bracket schedule. This models a wage
	earner taking the standard deduction with no other income or credits.

	Params:
		grossWages = annual gross wages (before any deduction), in USD.
		status = filing status.

	Returns: the federal income tax owed, in USD (>= 0).
+/
double federalIncomeTax(double grossWages, FilingStatus status) @safe pure nothrow @nogc
in (grossWages >= 0, "grossWages must be non-negative")
{
	immutable taxable = grossWages - standardDeduction(status);
	if (taxable <= 0.0)
		return 0.0;

	auto brackets = (status == FilingStatus.single) ? singleBrackets : marriedBrackets;
	double tax = 0.0;
	// Bounded loop over a fixed 7-bracket schedule.
	foreach (i; 0 .. brackets.length)
	{
		immutable lower = brackets[i].floor;
		if (taxable <= lower)
			break;
		// Upper edge of this bracket is the next bracket's floor, or +inf.
		immutable upper = (i + 1 < brackets.length) ? brackets[i + 1].floor : double.infinity;
		immutable slice = (taxable < upper ? taxable : upper) - lower;
		tax += slice * brackets[i].rate;
	}
	return tax;
}

/// SSA 2025 Social Security wage base — earnings above this are not taxed for
/// Social Security (USD).
enum socialSecurityWageBase = 176_100.0;
/// Social Security employee rate (fraction).
enum socialSecurityRate = 0.062;
/// Medicare base employee rate (fraction).
enum medicareRate = 0.0145;
/// Additional Medicare surtax rate on wages above the threshold (fraction).
enum additionalMedicareRate = 0.009;

/++
	Additional Medicare surtax threshold by filing status (USD). Wages above
	this incur an extra 0.9% Medicare tax.
+/
double additionalMedicareThreshold(FilingStatus status) @safe pure nothrow @nogc
{
	final switch (status)
	{
		case FilingStatus.single:  return 200_000.0;
		case FilingStatus.married: return 250_000.0;
	}
}

/++
	Employee-side FICA payroll tax for 2025.

	Social Security is 6.2% of wages up to the wage base. Medicare is 1.45% of
	all wages, plus an Additional Medicare surtax of 0.9% on wages above the
	filing-status threshold.

	Params:
		grossWages = annual gross wages, in USD.
		status = filing status (affects only the Additional Medicare threshold).

	Returns: total employee FICA tax, in USD (>= 0).
+/
double ficaTax(double grossWages, FilingStatus status) @safe pure nothrow @nogc
in (grossWages >= 0, "grossWages must be non-negative")
{
	immutable ssBase = (grossWages < socialSecurityWageBase) ? grossWages : socialSecurityWageBase;
	immutable socialSecurity = ssBase * socialSecurityRate;

	double medicare = grossWages * medicareRate;
	immutable threshold = additionalMedicareThreshold(status);
	if (grossWages > threshold)
		medicare += (grossWages - threshold) * additionalMedicareRate;

	return socialSecurity + medicare;
}

/++
	Estimated state income tax using a flat marginal rate.

	Most state paycheck estimates are dominated by a single effective rate, and
	nine states levy no wage income tax at all (pass `stateRatePct = 0`). This
	applies `stateRatePct` to gross wages — a deliberately simple estimate, not
	a bracket-accurate state calculation.

	Params:
		grossWages = annual gross wages, in USD.
		stateRatePct = flat state income-tax rate, in percent (e.g. 5.0).

	Returns: estimated state income tax, in USD (>= 0).
+/
double stateIncomeTax(double grossWages, double stateRatePct) @safe pure nothrow @nogc
in (grossWages >= 0, "grossWages must be non-negative")
in (stateRatePct >= 0, "stateRatePct must be non-negative")
{
	return grossWages * (stateRatePct / 100.0);
}

/++
	A full paycheck breakdown: the components and the resulting net pay.
	All figures are annual USD amounts.
+/
struct PayBreakdown
{
	double gross;    /// Annual gross wages.
	double federal;  /// Federal income tax.
	double fica;     /// Employee FICA (Social Security + Medicare).
	double state;    /// Estimated state income tax.
	double net;      /// Take-home pay = gross - federal - fica - state.

	/// Effective total tax rate (all taxes ÷ gross). `double.nan` if gross is 0.
	double effectiveRate() const @safe pure nothrow @nogc
	{
		if (gross == 0.0)
			return double.nan;
		return (federal + fica + state) / gross;
	}
}

/++
	Annual take-home pay: gross wages minus federal income tax, FICA, and an
	estimated flat state income tax.

	Params:
		grossWages = annual gross wages, in USD.
		status = filing status.
		stateRatePct = flat state income-tax rate, in percent (0 for no-tax states).

	Returns: a `PayBreakdown` with every component and the net take-home pay.
+/
PayBreakdown takeHomePay(double grossWages, FilingStatus status,
                         double stateRatePct) @safe pure nothrow @nogc
in (grossWages >= 0, "grossWages must be non-negative")
in (stateRatePct >= 0, "stateRatePct must be non-negative")
{
	PayBreakdown b;
	b.gross   = grossWages;
	b.federal = federalIncomeTax(grossWages, status);
	b.fica    = ficaTax(grossWages, status);
	b.state   = stateIncomeTax(grossWages, stateRatePct);
	b.net     = grossWages - b.federal - b.fica - b.state;
	return b;
}

/++
	Convert an hourly wage to an annual salary.

	Params:
		hourlyRate = pay per hour, in USD.
		hoursPerWeek = scheduled hours per week (e.g. 40).
		weeksPerYear = paid weeks per year (default 52).

	Returns: `hourlyRate * hoursPerWeek * weeksPerYear`.
+/
double hourlyToAnnual(double hourlyRate, double hoursPerWeek,
                      double weeksPerYear = 52.0) @safe pure nothrow @nogc
in (hourlyRate >= 0, "hourlyRate must be non-negative")
in (hoursPerWeek >= 0, "hoursPerWeek must be non-negative")
in (weeksPerYear > 0, "weeksPerYear must be positive")
{
	return hourlyRate * hoursPerWeek * weeksPerYear;
}

/++
	Convert an annual salary to an equivalent hourly wage.

	Params:
		annualSalary = yearly pay, in USD.
		hoursPerWeek = scheduled hours per week (e.g. 40).
		weeksPerYear = paid weeks per year (default 52).

	Returns: the implied hourly rate. `double.nan` if the annual hours are 0.
+/
double annualToHourly(double annualSalary, double hoursPerWeek,
                      double weeksPerYear = 52.0) @safe pure nothrow @nogc
in (annualSalary >= 0, "annualSalary must be non-negative")
in (hoursPerWeek >= 0, "hoursPerWeek must be non-negative")
in (weeksPerYear > 0, "weeksPerYear must be positive")
{
	immutable annualHours = hoursPerWeek * weeksPerYear;
	if (annualHours == 0.0)
		return double.nan;
	return annualSalary / annualHours;
}

// -------------------------------------------------------------------------
// Unit tests — run with `dub test`.
// -------------------------------------------------------------------------

/// Small helper so float comparisons in tests read cleanly.
private bool approx(double a, double b, double tol = 1e-2) @safe pure nothrow @nogc
{
	immutable d = a - b;
	return (d < 0 ? -d : d) <= tol;
}

@safe unittest
{
	// Standard deductions match the 2025 IRS figures in the reference CSV.
	assert(standardDeduction(FilingStatus.single) == 15_000.0);
	assert(standardDeduction(FilingStatus.married) == 30_000.0);
	// Income fully absorbed by the deduction owes no federal income tax.
	assert(federalIncomeTax(15_000, FilingStatus.single) == 0.0);
	assert(federalIncomeTax(0, FilingStatus.married) == 0.0);
}

@safe unittest
{
	// Single, $65,000 gross => taxable 50,000.
	// 10% of 11,925 = 1,192.50
	// 12% of (48,475-11,925)=36,550 => 4,386.00
	// 22% of (50,000-48,475)=1,525 => 335.50
	// total = 5,914.00
	assert(approx(federalIncomeTax(65_000, FilingStatus.single), 5_914.00, 1e-2));
}

@safe unittest
{
	// Married, $120,000 gross => taxable 90,000, all within first two brackets.
	// 10% of 23,850 = 2,385.00
	// 12% of (90,000-23,850)=66,150 => 7,938.00
	// total = 10,323.00
	assert(approx(federalIncomeTax(120_000, FilingStatus.married), 10_323.00, 1e-2));
}

@safe unittest
{
	// Top-bracket sanity: single, $700,000 taxable crosses into 37%.
	// Bracket-sum through 626,350 then 37% on the remainder must be positive
	// and strictly greater than a flat 35% of the same taxable base is not
	// required; just verify monotonic growth and 37% slice presence.
	immutable lo = federalIncomeTax(300_000, FilingStatus.single);
	immutable hi = federalIncomeTax(700_000, FilingStatus.single);
	assert(hi > lo);
	// Marginal dollar above 626,350 taxable (=> 641,350 gross) is taxed at 37%.
	immutable a = federalIncomeTax(641_350 + 15_000, FilingStatus.single);
	immutable b = federalIncomeTax(641_350 + 15_000 + 1_000, FilingStatus.single);
	assert(approx(b - a, 1_000 * 0.37, 1e-6));
}

@safe unittest
{
	// FICA below the Additional-Medicare threshold: 6.2% + 1.45%.
	immutable f = ficaTax(80_000, FilingStatus.single);
	assert(approx(f, 80_000 * (0.062 + 0.0145), 1e-6)); // 6,120.00
}

@safe unittest
{
	// Social Security caps at the wage base; Medicare does not.
	// $300,000 single: SS = 176,100*6.2% = 10,918.20
	//   Medicare = 300,000*1.45% = 4,350.00
	//   Addl Medicare = (300,000-200,000)*0.9% = 900.00
	//   total = 16,168.20
	immutable f = ficaTax(300_000, FilingStatus.single);
	assert(approx(f, 16_168.20, 1e-2));
	// Exactly at the wage base, SS is the full capped amount.
	assert(approx(ficaTax(176_100, FilingStatus.married),
	              176_100 * 0.062 + 176_100 * 0.0145, 1e-6));
}

@safe unittest
{
	// Flat state tax, including the no-income-tax case.
	assert(approx(stateIncomeTax(65_000, 5.0), 3_250.0, 1e-9));
	assert(stateIncomeTax(65_000, 0.0) == 0.0); // e.g. TX, FL, WA...
}

@safe unittest
{
	// Full take-home breakdown for a single filer in a 5% flat-tax state.
	immutable b = takeHomePay(65_000, FilingStatus.single, 5.0);
	assert(approx(b.federal, 5_914.00, 1e-2));
	assert(approx(b.fica, 65_000 * 0.0765, 1e-2)); // 4,972.50
	assert(approx(b.state, 3_250.00, 1e-2));
	// net = 65,000 - 5,914 - 4,972.50 - 3,250 = 50,863.50
	assert(approx(b.net, 50_863.50, 1e-2));
	// Components reconcile to gross.
	assert(approx(b.gross - (b.federal + b.fica + b.state), b.net, 1e-6));
	// Effective rate = total tax / gross.
	assert(approx(b.effectiveRate, (b.federal + b.fica + b.state) / 65_000.0, 1e-9));
	import std.math : isNaN;
	assert(isNaN(takeHomePay(0, FilingStatus.single, 5.0).effectiveRate));
}

@safe unittest
{
	// Wage-basis conversions round-trip.
	assert(approx(hourlyToAnnual(25.0, 40.0), 52_000.0, 1e-9));
	assert(approx(annualToHourly(52_000.0, 40.0), 25.0, 1e-9));
	assert(approx(hourlyToAnnual(30.0, 37.5, 50.0), 56_250.0, 1e-9));
	import std.math : isNaN;
	assert(isNaN(annualToHourly(52_000.0, 0.0)));
}
