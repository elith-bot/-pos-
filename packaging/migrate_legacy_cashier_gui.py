"""Windows-friendly file picker for the legacy cashier converter."""
from concurrent.futures import ThreadPoolExecutor
import ctypes
from ctypes import wintypes
from pathlib import Path
import sqlite3
from subprocess import list2cmdline
import sys
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

from migrate_legacy_cashier import convert, legacy_project, validate_owner_credentials


def ensure_windows_admin():
    if sys.platform != 'win32':
        return True
    shell = ctypes.windll.shell32
    if shell.IsUserAnAdmin():
        return True

    script = Path(__file__).resolve()
    run_as = shell.ShellExecuteW
    run_as.argtypes = [
        wintypes.HWND, wintypes.LPCWSTR, wintypes.LPCWSTR,
        wintypes.LPCWSTR, wintypes.LPCWSTR, ctypes.c_int,
    ]
    run_as.restype = ctypes.c_ssize_t
    result = run_as(None, 'runas', sys.executable, list2cmdline([str(script)]),
                    str(script.parent), 1)
    if result <= 32:
        ctypes.windll.user32.MessageBoxW(
            None, 'افتح أداة التحويل مجدداً ووافق على طلب صلاحية المسؤول من ويندوز.',
            'أداة تحويل قاعدة الكاشير', 0x30,
        )
    return False


def main():
    if not ensure_windows_admin():
        return
    root = tk.Tk()
    root.title('تحويل قاعدة الكاشير القديمة')
    root.minsize(540, 180)
    root.columnconfigure(0, weight=1)
    panel = ttk.Frame(root, padding=20)
    panel.grid(sticky='nsew')
    panel.columnconfigure(1, weight=1)

    source_path = tk.StringVar()
    owner_username = tk.StringVar()
    owner_password = tk.StringVar()
    status = tk.StringVar()
    ttk.Label(panel, text='مسار قاعدة البيانات القديمة').grid(
        row=0, column=0, columnspan=2, sticky='e', pady=(0, 8))
    entry = ttk.Entry(panel, textvariable=source_path, width=60)
    entry.grid(row=1, column=1, sticky='ew')

    def browse():
        path = filedialog.askopenfilename(
            parent=root,
            title='اختر قاعدة البيانات القديمة',
            filetypes=[('SQLite', '*.db *.sqlite *.sqlite3'), ('All files', '*.*')],
        )
        if path:
            source_path.set(path)
            status.set('')

    browse_button = ttk.Button(panel, text='تصفح…', command=browse)
    browse_button.grid(row=1, column=0, padx=(0, 8))

    owner_fields = ttk.LabelFrame(panel, text='حساب مالك جديد (اختياري)', padding=10)
    owner_fields.grid(row=2, column=0, columnspan=2, sticky='ew', pady=(14, 0))
    owner_fields.columnconfigure(0, weight=1)
    ttk.Label(owner_fields, text='اسم المستخدم').grid(row=0, column=1, sticky='e', padx=(8, 0))
    username_entry = ttk.Entry(owner_fields, textvariable=owner_username)
    username_entry.grid(row=0, column=0, sticky='ew')
    ttk.Label(owner_fields, text='كلمة المرور (8 أحرف على الأقل)').grid(
        row=1, column=1, sticky='e', padx=(8, 0), pady=(8, 0))
    password_entry = ttk.Entry(owner_fields, textvariable=owner_password, show='*')
    password_entry.grid(row=1, column=0, sticky='ew', pady=(8, 0))

    with ThreadPoolExecutor(max_workers=1) as worker:
        pending = None

        def finish(output):
            nonlocal pending
            if not pending.done():
                root.after(120, finish, output)
                return
            try:
                counts = pending.result()
            except FileExistsError:
                status.set('اختر اسماً جديداً للملف الناتج.')
            except ModuleNotFoundError:
                messagebox.showerror(
                    'تعذر التحويل', 'مكتبات بايثون المطلوبة غير مثبتة. ثبّت مكتبات المشروع.',
                    parent=root,
                )
                status.set('تعذر التحويل.')
            except (OSError, ValueError, sqlite3.Error, KeyError) as error:
                messagebox.showerror('تعذر التحويل', str(error), parent=root)
                status.set('تعذر التحويل. تحقق من الملف ومسار الحفظ.')
            else:
                status.set('اكتمل التحويل')
                details = f'تم حفظ القاعدة الجديدة في:\n{output}'
                if counts['owner_created']:
                    owner_password.set('')
                    details += '\nتم إنشاء حساب المالك الجديد.'
                if counts['missing_images']:
                    details += f"\nصور لم تتوفر ملفاتها: {counts['missing_images']}"
                messagebox.showinfo('اكتمل التحويل', details, parent=root)
            finally:
                pending = None
                for control in controls:
                    control.state(['!disabled'])

        def start():
            nonlocal pending
            if pending is not None:
                return
            value = source_path.get().strip().strip('"')
            source = Path(value).resolve()
            if not value or not source.is_file():
                messagebox.showwarning('اختر القاعدة القديمة', 'أدخل مسار ملف موجود أو اختره من «تصفح».', parent=root)
                return
            try:
                owner = validate_owner_credentials(owner_username.get(), owner_password.get())
            except ValueError as error:
                messagebox.showwarning('بيانات المالك', str(error), parent=root)
                return
            filename = filedialog.asksaveasfilename(
                parent=root, title='احفظ قاعدة الكاشير الجديدة',
                initialdir=str(source.parent), initialfile='cashier.db',
                defaultextension='.db', filetypes=[('SQLite', '*.db')],
                confirmoverwrite=False,
            )
            if not filename:
                return
            output = Path(filename).resolve()
            if output.exists():
                messagebox.showwarning('الملف موجود', 'اختر اسماً جديداً للقاعدة المحوّلة.', parent=root)
                return
            for control in controls:
                control.state(['disabled'])
            status.set('جاري تحويل قاعدة البيانات…')
            pending = worker.submit(convert, source, None, output, legacy_project(source), owner=owner)
            root.after(120, finish, output)

        convert_button = ttk.Button(panel, text='تحويل وحفظ…', command=start)
        convert_button.grid(row=3, column=1, sticky='e', pady=(14, 8))
        controls = (entry, browse_button, username_entry, password_entry, convert_button)
        ttk.Label(panel, textvariable=status).grid(row=4, column=1, sticky='e')
        entry.bind('<Return>', lambda _: start())
        password_entry.bind('<Return>', lambda _: start())
        root.protocol('WM_DELETE_WINDOW', lambda: root.destroy() if pending is None else root.bell())
        entry.focus_set()
        root.mainloop()


if __name__ == '__main__':
    main()
