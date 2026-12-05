"""Windows-friendly file picker for the legacy cashier converter."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sqlite3
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

from migrate_legacy_cashier import convert, legacy_project


def main():
    root = tk.Tk()
    root.title('تحويل قاعدة الكاشير القديمة')
    root.minsize(540, 180)
    root.columnconfigure(0, weight=1)
    panel = ttk.Frame(root, padding=20)
    panel.grid(sticky='nsew')
    panel.columnconfigure(1, weight=1)

    source_path = tk.StringVar()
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
                if counts['missing_images']:
                    details += f"\nصور لم تتوفر ملفاتها: {counts['missing_images']}"
                messagebox.showinfo('اكتمل التحويل', details, parent=root)
            finally:
                pending = None
                for control in (entry, browse_button, convert_button):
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
            for control in (entry, browse_button, convert_button):
                control.state(['disabled'])
            status.set('جاري تحويل قاعدة البيانات…')
            pending = worker.submit(convert, source, None, output, legacy_project(source))
            root.after(120, finish, output)

        convert_button = ttk.Button(panel, text='تحويل وحفظ…', command=start)
        convert_button.grid(row=2, column=1, sticky='e', pady=(14, 8))
        ttk.Label(panel, textvariable=status).grid(row=3, column=1, sticky='e')
        entry.bind('<Return>', lambda _: start())
        root.protocol('WM_DELETE_WINDOW', lambda: root.destroy() if pending is None else root.bell())
        entry.focus_set()
        root.mainloop()


if __name__ == '__main__':
    main()
