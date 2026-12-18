package seasonal

import (
	"math"
	"testing"
	"time"
)

// Hồ Ngọc Đức's lunar calendar algorithm (https://www.informatik.uni-leipzig.de/~duc/amlich/),
// the reference for the Vietnamese calendar, used here only to verify the date table.

func jdFromDate(dd, mm, yy int) int {
	a := (14 - mm) / 12
	y := yy + 4800 - a
	m := mm + 12*a - 3
	return dd + (153*m+2)/5 + 365*y + y/4 - y/100 + y/400 - 32045
}

func jdToDate(jd int) (int, int, int) {
	a := jd + 32044
	b := (4*a + 3) / 146097
	c := a - (b*146097)/4
	d := (4*c + 3) / 1461
	e := c - (1461*d)/4
	m := (5*e + 2) / 153
	return e - (153*m+2)/5 + 1, m + 3 - 12*(m/10), b*100 + d - 4800 + m/10
}

func newMoon(k float64) float64 {
	t := k / 1236.85
	t2, t3, dr := t*t, t*t*t, math.Pi/180
	jd1 := 2415020.75933 + 29.53058868*k + 0.0001178*t2 - 0.000000155*t3
	jd1 += 0.00033 * math.Sin((166.56+132.87*t-0.009173*t2)*dr)
	m := 359.2242 + 29.10535608*k - 0.0000333*t2 - 0.00000347*t3
	mpr := 306.0253 + 385.81691806*k + 0.0107306*t2 + 0.00001236*t3
	f := 21.2964 + 390.67050646*k - 0.0016528*t2 - 0.00000239*t3
	c1 := (0.1734-0.000393*t)*math.Sin(m*dr) + 0.0021*math.Sin(2*dr*m)
	c1 -= 0.4068*math.Sin(mpr*dr) - 0.0161*math.Sin(dr*2*mpr)
	c1 -= 0.0004 * math.Sin(dr*3*mpr)
	c1 += 0.0104*math.Sin(dr*2*f) - 0.0051*math.Sin(dr*(m+mpr))
	c1 -= 0.0074*math.Sin(dr*(m-mpr)) + 0.0004*math.Sin(dr*(2*f+m))
	c1 -= 0.0004*math.Sin(dr*(2*f-m)) - 0.0006*math.Sin(dr*(2*f+mpr))
	c1 += 0.0010*math.Sin(dr*(2*f-mpr)) + 0.0005*math.Sin(dr*(2*mpr+m))
	var deltat float64
	if t < -11 {
		deltat = 0.001 + 0.000839*t + 0.0002261*t2 - 0.00000845*t3 - 0.000000081*t*t3
	} else {
		deltat = -0.000278 + 0.000265*t + 0.000262*t2
	}
	return jd1 + c1 - deltat
}

func sunLongitude(jdn float64) float64 {
	t := (jdn - 2451545.0) / 36525
	t2, dr := t*t, math.Pi/180
	m := 357.52910 + 35999.05030*t - 0.0001559*t2 - 0.00000048*t*t2
	l0 := 280.46645 + 36000.76983*t + 0.0003032*t2
	dl := (1.914600-0.004817*t-0.000014*t2)*math.Sin(dr*m) + (0.019993-0.000101*t)*math.Sin(dr*2*m) + 0.000290*math.Sin(dr*3*m)
	l := (l0 + dl) * dr
	return l - math.Pi*2*math.Floor(l/(math.Pi*2))
}

const tz = 7.0

func sunSector(dayNumber int) int {
	return int(sunLongitude(float64(dayNumber)-0.5-tz/24) / math.Pi * 6)
}
func newMoonDay(k int) int { return int(newMoon(float64(k)) + 0.5 + tz/24) }

func lunarMonth11(yy int) int {
	off := float64(jdFromDate(31, 12, yy) - 2415021)
	k := int(off / 29.530588853)
	nm := newMoonDay(k)
	if sunSector(nm) >= 9 {
		nm = newMoonDay(k - 1)
	}
	return nm
}

func leapMonthOffset(a11 int) int {
	k := int((float64(a11)-2415021.076998695)/29.530588853 + 0.5)
	i := 1
	arc := sunSector(newMoonDay(k + i))
	for {
		last := arc
		i++
		arc = sunSector(newMoonDay(k + i))
		if arc == last || i >= 14 {
			break
		}
	}
	return i - 1
}

// lunarToSolar converts a (non-leap) lunar date to the Gregorian calendar.
func lunarToSolar(ld, lm, ly int) time.Time {
	var a11, b11 int
	if lm < 11 {
		a11, b11 = lunarMonth11(ly-1), lunarMonth11(ly)
	} else {
		a11, b11 = lunarMonth11(ly), lunarMonth11(ly+1)
	}
	k := int(0.5 + (float64(a11)-2415021.076998695)/29.530588853)
	off := lm - 11
	if off < 0 {
		off += 12
	}
	if b11-a11 > 365 {
		if lo := leapMonthOffset(a11); off >= lo {
			off++
		}
	}
	d, m, y := jdToDate(newMoonDay(k+off) + ld - 1)
	return day(y, time.Month(m), d)
}

func TestLunarTableMatchesAlgorithm(t *testing.T) {
	for y := FirstYear; y <= LastYear; y++ {
		tet, ok := TetDate(y)
		if !ok {
			t.Fatalf("no Tết date for %d", y)
		}
		if want := lunarToSolar(1, 1, y); !tet.Equal(want) {
			t.Errorf("Tết %d: table %s, algorithm %s", y, tet.Format("2006-01-02"), want.Format("2006-01-02"))
		}
		tt, _ := TrungThuDate(y)
		if want := lunarToSolar(15, 8, y); !tt.Equal(want) {
			t.Errorf("Trung thu %d: table %s, algorithm %s", y, tt.Format("2006-01-02"), want.Format("2006-01-02"))
		}
	}
}

// Published dates (Vietnamese government calendar) as fixed anchors.
func TestLunarKnownDates(t *testing.T) {
	for _, c := range []struct {
		got  func(int) (time.Time, bool)
		year int
		want string
	}{
		{TetDate, 2025, "2025-01-29"}, {TetDate, 2026, "2026-02-17"}, {TetDate, 2027, "2027-02-06"},
		{TetDate, 2028, "2028-01-26"}, {TetDate, 2030, "2030-02-02"},
		{TrungThuDate, 2025, "2025-10-06"}, {TrungThuDate, 2026, "2026-09-25"}, {TrungThuDate, 2027, "2027-09-15"},
	} {
		d, ok := c.got(c.year)
		if !ok || d.Format("2006-01-02") != c.want {
			t.Errorf("%d: got %s, want %s", c.year, d.Format("2006-01-02"), c.want)
		}
	}
	if _, ok := TetDate(LastYear + 1); ok {
		t.Error("a year outside the table must report false")
	}
}
