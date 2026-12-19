import { Logo } from '@solotube/ui';
import Link from 'next/link';

/** 404 for any unknown address (English and Vietnamese together: the locale isn't known here). */
export function NotFoundView() {
  return (
    <main className="state" style={{ minHeight: '100vh', justifyContent: 'center' }}>
      <Logo size={72} title={null} />
      <h1 className="t">This page isn’t on Solo Tube</h1>
      <p className="d">
        The link may be wrong, or the video was removed.
        <br />
        <span className="vi">Trang này không có trên Solo Tube.</span>
      </p>
      <div className="row" style={{ gap: 8, marginTop: 24 }}>
        <Link href="/" className="btn primary lg">
          Home
        </Link>
        <Link href="/vi" className="btn ghost lg">
          Trang chủ
        </Link>
      </div>
    </main>
  );
}
